# frozen_string_literal: true

module Tiny
  class OrderImport
    class LinkConflict < StandardError; end

    CREATED = 'Pedido Shopify criado com sucesso'

    def self.call(kind, header, items)
      new(kind, header, items).call
    end

    def initialize(kind, header, items)
      @kind = kind.to_s
      @tiny_id = Integer(header.fetch('id').to_s, 10)
      raise ArgumentError, 'Pedido Tiny inválido' unless @tiny_id.positive? && %w[bh_shopping lagoa_seca rj].include?(@kind)

      @header = header
      @items = Array(items).map { |entry| entry.fetch('item') }
    end

    # No network inside the transaction. Serialize the Tiny identity first,
    # then use the exact numeric Shopify lock shared by polling and webhooks.
    def call
      ShopifyImportLock.with_order("tiny:#{@kind}:#{@tiny_id}") do
        remote_id = linked_id
        if remote_id
          ShopifyImportLock.with_order(remote_id) { persist(remote_id) }
        else
          persist(nil)
        end
      end
    rescue LinkConflict
      Rails.logger.warn "[Tiny] Conflicting order links kind=#{@kind} tiny_id=#{@tiny_id}. Manual reconciliation required."
      nil
    end

    private

    def tiny_orders
      Order.where(kinds: @kind, tiny_order_id: @tiny_id)
    end

    def linked_id
      # Never infer identity from the buyer, a SKU or user-controlled checkout notes.
      tracking = Attempt.where(status: :success, requisition: CREATED, tiny_order_id: @tiny_id)
        .where('tracking LIKE ?', "kind:#{@kind}|%").pluck(:tracking)
      ids = tracking.filter_map do |entry|
        entry[/\Akind:#{Regexp.escape(@kind)}\|shopify_order_id:([1-9]\d*)(?:\||\z)/, 1]
      end
      tiny_orders.pluck(:shopify_order_id).compact_blank.each do |id|
        ids << Shopify::OrderImporter.remote_id(id, 'Order')
      rescue ArgumentError
        raise LinkConflict
      end
      raise LinkConflict if ids.uniq.many?
      ids.first
    end

    def persist(remote_id)
      local = single(tiny_orders)
      remote = single(Order.where(shopify_order_id: [remote_id, "gid://shopify/Order/#{remote_id}"])) if remote_id
      raise LinkConflict if remote && remote.tiny_order_id.present? && remote != local
      raise LinkConflict if remote&.kinds.present? && remote.kinds != @kind
      raise LinkConflict if local&.shopify_order_id.present? && local != remote

      order = remote || local || Order.new
      archive_provisional!(local, remote) if local && remote && local != remote
      order.kinds = @kind
      order.tiny_order_id = @tiny_id
      order.shopify_order_id = remote_id if remote_id && order.shopify_order_id.blank?
      order.tags = @header['nome_vendedor'] if @header['nome_vendedor'].present?
      order.tiny_creation_date = @header['data_pedido'] if @header['data_pedido'].present?
      order.save! if order.new_record? || order.changed?
      apply_items(order)
      order
    end

    def single(scope)
      rows = scope.order(:id).limit(2).lock.to_a
      raise LinkConflict if rows.many?
      rows.first
    end

    # Only a plain Tiny placeholder can be superseded. Keep its historical
    # items and links intact, and never redirect a customer's or fiscal record.
    def archive_provisional!(local, remote)
      raise LinkConflict if local.shopify_order_id.present? || local.shopify_creation_date || local.shopify_updated_at ||
        local.customer_id || local.location_id || local.current_total_price || local.current_total_discounts ||
        local.staff_id.present? || local.staff_name.present? || local.iglu_payments.present? ||
        local.note_attributes.present? || local.discount_codes.present? ||
        FiscalNote.where(order_id: local.id).lock.first ||
        (@items.empty? && local.order_items.exists?) ||
        local.order_items.where.not(shopify_line_item_id: nil).exists?

      remote.tags ||= local.tags
      remote.tiny_creation_date ||= local.tiny_creation_date
      local.update!(reconciled_into_order_id: remote.id)
    end

    def apply_items(order)
      return if @items.empty?

      existing = order.order_items.order(:id).lock.to_a
      snapshot = order.shopify_updated_at.present? || existing.any? { |line| line.shopify_line_item_id.present? }
      grouped = existing.group_by { |line| line.sku.to_s.downcase }
      products = Product.where(sku: @items.filter_map { |item| item['codigo'].presence }.uniq)
        .order(:id).pluck(:sku, :id).each_with_object({}) { |(sku, id), map| map[sku.downcase] ||= id }

      @items.each do |item|
        sku = item['codigo'].to_s
        key = sku.downcase
        line = grouped[key]&.shift || order.order_items.build(sku: sku)
        line.product_id ||= products[key]
        # A Tiny-only line without a local product was never valid in Honey.
        next if line.product_id.nil? && line.shopify_line_item_id.blank?

        line.order_tiny_id = @tiny_id
        line.tiny_product_id = item['id_produto'] if item['id_produto'].present?
        line["order_date_#{@kind}"] = @header['data_pedido'] if @header['data_pedido'].present?
        line.tiny_original_quantity ||= item['quantidade'].to_i
        if snapshot
          # A Shopify snapshot owns net units and prices, including refunds
          # and removed lines. Never bring them back with the original Tiny sale.
          line.assign_attributes(price: item['valor_unitario'], quantity: 0, canceled: true) if line.new_record?
        else
          line.assign_attributes(price: item['valor_unitario'], quantity: item['quantidade'])
        end
        line.save! if line.new_record? || line.changed?
      end
    end
  end
end
