require 'bigdecimal'

module Shopify
  # Both polling and webhooks enter here. Network reads happen before this
  # transaction; the durable import lock also serializes first-time inserts.
  class OrderImporter
    def self.remote_id(value, type)
      match = value.to_s.match(/\A(?:gid:\/\/shopify\/#{Regexp.escape(type)}\/)?([1-9]\d*)\z/)
      raise ArgumentError, "Identificador Shopify #{type} inválido" unless match

      match[1]
    end

    def self.timestamp(value)
      return nil if value.blank?
      return value if value.is_a?(Time) || value.is_a?(ActiveSupport::TimeWithZone)

      Time.iso8601(value.to_s)
    end

    def self.stale?(stored, incoming)
      stored.present? && (incoming.nil? || incoming < stored)
    end

    def self.call(data)
      new(data).call
    end

    def initialize(data)
      @data = data.as_json.deep_stringify_keys
      @id = self.class.remote_id(@data.fetch('id'), 'Order')
    end

    def call
      ShopifyImportLock.with_order(@id) do
        # Historic duplicates are retained. Always use the oldest local record
        # and the newest watermark across duplicates, without requiring a unique index.
        records = Order.where(shopify_order_id: [@id, "gid://shopify/Order/#{@id}"]).order(:id).lock.to_a
        order = records.first || Order.new(shopify_order_id: @id)
        incoming_time = self.class.timestamp(@data['updated_at'])
        next order if self.class.stale?(records.filter_map(&:shopify_updated_at).max, incoming_time)
        next order if incoming_time && incoming_time == order.shopify_updated_at && regressive_snapshot?(order)

        assign_order(order, incoming_time)
        order.save! if order.new_record? || order.changed?
        reconcile_items(order) if @data.key?('line_items')
        order
      end
    end

    private

    # Shopify timestamps can tie to the second. A late copy of the original
    # sale must not reopen a cancellation, erase a refund or undo payment.
    # A genuinely newer timestamp still accepts a subsequent order edit.
    def regressive_snapshot?(order)
      return true if order.shopify_cancelled_at && @data.key?('cancelled_at') && @data['cancelled_at'].blank?
      return true if @data.key?('refunds') && order.shopify_refunded_amount && refunded_amount < order.shopify_refunded_amount
      return true if restores_reduced_items?(order)
      return false unless @data.key?('financial_status')

      case order.shopify_financial_status
      when 'refunded'
        @data['financial_status'] != 'refunded'
      when 'partially_refunded'
        !%w[partially_refunded refunded].include?(@data['financial_status'])
      when 'paid'
        @data['financial_status'].blank? || %w[pending authorized partially_paid].include?(@data['financial_status'])
      else
        false
      end
    end

    # A sale edit can reduce a line without issuing a refund. In a tie, keep
    # the reduced snapshot as a whole so totals and units remain consistent.
    def restores_reduced_items?(order)
      return false unless @data['line_items'].is_a?(Array)
      reduced = order.order_items.where.not(shopify_line_item_id: nil)
                     .where('canceled = ? OR quantity < shopify_original_quantity', true)
                     .pluck(:shopify_line_item_id, :quantity).to_h
      return false if reduced.empty?

      @data['line_items'].any? do |line|
        next false unless line.key?('current_quantity') && line['id'].present?

        prior = reduced[self.class.remote_id(line['id'], 'LineItem')]
        prior && Integer(line['current_quantity'].to_s, 10) > prior
      end
    end

    def assign_order(order, incoming_time)
      if @data.key?('created_at')
        created_at = self.class.timestamp(@data['created_at'])
        order.shopify_creation_date = created_at if created_at
        order.created_at = created_at if order.new_record? && created_at
      end
      tied = incoming_time && incoming_time == order.shopify_updated_at
      order.shopify_updated_at = incoming_time if incoming_time
      %w[current_total_price current_total_discounts].each do |field|
        order.public_send("#{field}=", @data[field].nil? ? nil : BigDecimal(@data[field].to_s)) if @data.key?(field)
      end
      { 'financial_status' => :shopify_financial_status, 'fulfillment_status' => :shopify_fulfillment_status,
        'cancelled_at' => :shopify_cancelled_at }.each do |remote, local|
        next if tied && remote == 'fulfillment_status' && order.shopify_fulfillment_status.present? && @data[remote].blank?
        order.public_send("#{local}=", @data[remote]) if @data.key?(remote)
      end
      if @data.key?('fulfillments')
        order.shopify_tracking = tied ? merge_tracking(order.shopify_tracking) : tracking
      end
      order.shopify_refunded_amount = refunded_amount if @data.key?('refunds')
      assign_notes(order)

      attach_customer(order, @data['customer'])
    end

    # A bad profile must not cost us the sale. Savepoints isolate customer
    # validation failures without committing anything if a line later fails.
    # Connection errors and deadlocks still abort the whole transaction.
    def attach_customer(order, data)
      return unless data.is_a?(Hash) && data['id'].present?

      only_id = (data.keys - %w[id admin_graphql_api_id]).empty?
      customer = Customer.transaction(requires_new: true) do
        if only_id
          CustomerIdentity.unique_local(data['id'], scope: Customer.lock)
        else
          CustomerImporter.call(data)
        end
      end
      if customer&.persisted?
        order.customer = customer
        unless only_id
          order.shopify_customer_repair_pending = false
          order.shopify_customer_repair_at = nil
        end
      else
        order.shopify_customer_repair_pending = true
      end
    rescue CustomerImporter::AmbiguousIdentity, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved,
           ActiveRecord::ValueTooLong, ActiveRecord::RangeError, ActiveRecord::NotNullViolation, ArgumentError, TypeError
      order.shopify_customer_repair_pending = true
      Rails.logger.warn "[Shopify] Customer repair pending for order=#{@id}"
    end

    def assign_notes(order)
      if @data.key?('note_attributes')
        raw = @data['note_attributes'] || []
        notes = Orders.extract_note_attributes_from_hash(raw)
        order.note_attributes = raw
        order.staff_id = notes['staff_ID'] if notes['staff_ID'].present?
        order.staff_name = notes['staff_name'] if notes['staff_name'].present?
        order.iglu_payments = Orders.parse_iglu_payments(notes['iglu_payments']) if notes.key?('iglu_payments')
        location = if notes['location_ID'].present?
          Location.find_by(shopify_location_id: notes['location_ID'])
        elsif order.location_id.nil?
          Location.find_by(slug: 'log+')
        end
        order.location = location if location
      end
      return unless @data.key?('discount_codes') || @data.key?('note_attributes')

      raw = @data.fetch('note_attributes', order.note_attributes) || []
      notes = Orders.extract_note_attributes_from_hash(raw)
      codes = if @data.key?('discount_codes')
        Array(@data['discount_codes']).map { |discount| discount['code'] }
      else
        Array(order.discount_codes)
      end
      codes += raw.select { |note| note['name'] == 'discount_codes' }.map { |note| note['value'] }
      extra_codes = note_discount_descriptions(notes['order_discounts_info'])
      codes += extra_codes || Array(order.discount_codes)
      order.discount_codes = codes.select { |code| code.is_a?(String) && code.present? }.uniq
    end

    # Optional POS metadata must not prevent an otherwise valid sale from
    # reaching Honey. Prices, quantities and provider timestamps remain strict.
    def note_discount_descriptions(raw)
      return [] if raw.blank?

      discounts = raw.is_a?(String) ? JSON.parse(raw) : raw
      return nil unless discounts.is_a?(Array)

      discounts.filter_map { |discount| discount['description'] if discount.is_a?(Hash) }
    rescue JSON::ParserError
      Rails.logger.warn '[Shopify::Orders] Metadados opcionais de desconto inválidos ignorados.'
      nil
    end

    def reconcile_items(order)
      lines = @data.fetch('line_items')
      raise ArgumentError, 'Itens Shopify inválidos' unless lines.is_a?(Array)

      existing = order.order_items.order(:id).lock.to_a
      indexed = existing.select { |row| row.shopify_line_item_id.present? }.index_by(&:shopify_line_item_id)
      by_sku = existing.group_by { |item| item.sku.presence }
      unlinked = existing.select { |row| row.shopify_line_item_id.blank? }.group_by { |item| item.sku.presence }
      skus = lines.filter_map { |line| line['sku'].presence }.uniq
      products = Product.where(sku: skus).order(:id).pluck(:sku, :id).each_with_object({}) do |(sku, id), map|
        map[sku.downcase] ||= id
      end
      used = {}
      seen_ids = {}
      lines.each do |line|
        remote_id = line['id'].present? ? self.class.remote_id(line['id'], 'LineItem') : nil
        raise ArgumentError, 'Identificador de item Shopify repetido' if remote_id && seen_ids[remote_id]
        seen_ids[remote_id] = true if remote_id
        sku = line['sku'].presence
        item = remote_id && indexed[remote_id]
        raise ArgumentError, 'Item Shopify ambíguo' if item && used[item.id]
        unless item
          candidates = (remote_id ? unlinked : by_sku)[sku]
          candidates.shift while candidates&.first && used[candidates.first.id]
          item = candidates&.shift || order.order_items.build
        end
        sku = item.sku.presence unless line.key?('sku')
        if item.sku.presence != sku || !item.product_id
          item.product_id = sku && products[sku.downcase]
        end
        original = Integer(line.fetch('quantity').to_s, 10)
        quantity = Integer(line.fetch('current_quantity', original).to_s, 10)
        raise ArgumentError, 'Quantidade Shopify inválida' if quantity.negative? || original.negative?
        if !line.key?('current_quantity') && item.persisted? && item.shopify_line_item_id.present? &&
           (item.canceled? || item.shopify_original_quantity.to_i > item.quantity.to_i)
          quantity = [quantity, item.quantity.to_i].min
        end
        quantity = 0 if order.shopify_cancelled_at.present?
        price = BigDecimal(line.fetch('price').to_s)
        raise ArgumentError, 'Preço Shopify inválido' unless price.finite? && !price.negative?

        item.tiny_original_quantity ||= item.quantity if item.order_tiny_id.present?
        item.assign_attributes(shopify_line_item_id: remote_id || item.shopify_line_item_id, sku: sku,
          price: price.to_s('F'), quantity: quantity, shopify_original_quantity: original, canceled: quantity.zero?)
        item.save! if item.new_record? || item.changed?
        used[item.id] = true
      end
      existing.each do |item|
        next if used[item.id] || (item.canceled? && item.quantity == 0)

        item.tiny_original_quantity ||= item.quantity if item.order_tiny_id.present?
        item.update!(quantity: 0, canceled: true)
      end
    end

    def merge_tracking(previous)
      rows = Array(previous).index_by { |entry| entry['id'].to_s }
      tracking.each do |entry|
        id = entry['id'].to_s
        prior = rows[id]
        if prior
          old = self.class.timestamp(prior['updated_at'])
          fresh = self.class.timestamp(entry['updated_at'])
          next if self.class.stale?(old, fresh)
          entry = prior.merge(entry) { |_, a, b| b.blank? && old == fresh ? a : b }
        end
        rows[id] = entry
      end
      rows.values
    end

    def tracking
      Array(@data['fulfillments']).map do |fulfillment|
        fulfillment.slice('id', 'status', 'shipment_status', 'tracking_company', 'tracking_number',
          'tracking_numbers', 'tracking_url', 'tracking_urls', 'updated_at')
      end
    end

    def refunded_amount
      seen = []
      Array(@data['refunds']).sum(BigDecimal('0')) do |refund|
        Array(refund['transactions']).sum(BigDecimal('0')) do |transaction|
          next BigDecimal('0') unless transaction['kind'] == 'refund' && transaction['status'] == 'success'
          id = transaction['id']&.to_s
          next BigDecimal('0') if id && seen.include?(id)
          seen << id if id
          BigDecimal(transaction.fetch('amount').to_s)
        end
      end
    end
  end
end
