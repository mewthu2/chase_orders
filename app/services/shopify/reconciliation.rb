# frozen_string_literal: true

require 'digest'

module Shopify
  # One page per job, separate checkpoints for customers and orders. Only the
  # last page advances the watermark. A crash can repeat a page, never skip it.
  class Reconciliation
    class Failure < StandardError; end

    PAGE_SIZE = 50
    OVERLAP = 5.minutes
    SETTLE = 2.minutes
    WINDOW = 24.hours
    LEASE = 5.minutes

    def self.call(resource)
      raise ArgumentError unless %w[orders customers].include?(resource)
      return :paused unless ShopifyWebhookEvent.enabled?

      ShopifyWebhookEvent.without_payload_logs { new(resource).call }
    end

    def initialize(resource)
      @resource = resource
      @token = SecureRandom.uuid
    end

    def call
      status = claim
      return status unless status == :claimed

      response = WebhookRest.get(path: @resource, query: query)
      rows = response.body.fetch(@resource)
      raise Failure unless rows.is_a?(Array) && rows.length <= PAGE_SIZE

      page = response.next_page_info
      if page
        raise Failure unless page.is_a?(String) && page.present? && page != @cursor.page_info && rows.any?
      end

      rows.each do |row|
        raise Failure if Time.current >= @cursor.lease_until
        raise Failure unless import!(row)
      end

      # A worker returning after takeover must not advance or release its successor.
      progress = if page
        { page_info: page }
      else
        { completed_at: @cursor.window_end, window_end: nil, page_info: nil }
      end
      raise Failure unless release(progress) == 1

      page ? :more : :complete
    rescue StandardError => error
      # Expired Shopify page tokens are replayed from the same fixed lower
      # bound. Transient failures keep the token, including a throttled request.
      reset_page = @cursor&.page_info && error.respond_to?(:response) &&
        error.response.respond_to?(:code) && [400, 422].include?(error.response.code.to_i)
      release(reset_page ? { page_info: nil } : {}) if @cursor&.persisted?
      raise Failure, "#{@resource} (#{error.class.name})", cause: nil
    end

    private

    def claim
      @cursor = ShopifyReconciliationCursor.find_or_create_by!(resource: @resource)
      @cursor.with_lock do
        now = Time.current.utc.change(usec: 0)
        next :busy if @cursor.lease_until && @cursor.lease_until > now

        upper = now - SETTLE
        if @cursor.completed_at
          upper = [upper, @cursor.completed_at + WINDOW].min
          next :current if @cursor.completed_at >= upper
        end

        @cursor.update!(window_end: @cursor.window_end || upper, lease_token: @token, lease_until: now + LEASE)
        :claimed
      end
    end

    def query
      # Shopify carries filters in the opaque page token. Only limit is repeated.
      return { page_info: @cursor.page_info, limit: PAGE_SIZE } if @cursor.page_info.present?

      lower = @cursor.completed_at ? @cursor.completed_at - OVERLAP : @cursor.window_end - WINDOW
      params = { updated_at_min: lower.utc.iso8601, updated_at_max: @cursor.window_end.utc.iso8601, limit: PAGE_SIZE }
      if @resource == 'orders'
        params.merge(status: 'any', fields: Orders::IMPORT_FIELDS)
      else
        params.merge(fields: (WebhookPayload::CUSTOMER_FIELDS - ['name']).join(','))
      end
    end

    def import!(row)
      raise Failure unless row.is_a?(Hash) && OrderImporter.timestamp(row['updated_at'])
      type = @resource == 'orders' ? 'Order' : 'Customer'
      OrderImporter.remote_id(row.fetch('id'), type)

      if @resource == 'orders'
        raise Failure unless row['created_at'].present? && row['line_items'].is_a?(Array)
      else
        raise Failure unless %w[tags orders_count total_spent].all? { |key| row.key?(key) }
      end
      persist_or_defer!(row)
    end

    # A local validation problem must not starve unrelated records. The
    # encrypted receipt must exist before the cursor can move. An invalid
    # source, a DB failure or a failed receipt leaves the page unconfirmed.
    def persist_or_defer!(row)
      if @resource == 'orders'
        Orders.import_webhook_order!(row)
      else
        Orders.import_webhook_customer!(row)
      end
    rescue CustomerImporter::AmbiguousIdentity, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved,
           ActiveRecord::ValueTooLong, ActiveRecord::RangeError, ActiveRecord::NotNullViolation
      topic = @resource == 'orders' ? 'orders/updated' : 'customers/update'
      fingerprint = Digest::SHA256.hexdigest(JSON.generate(WebhookPayload.reduce(topic, row)))
      receipt = ShopifyWebhookEvent.capture!(delivery_id: "reconcile-#{@resource}-#{fingerprint}", topic: topic, payload: row)
      receipt.persisted? && !receipt.processed_at
    end

    def release(progress)
      ShopifyReconciliationCursor.where(id: @cursor.id, lease_token: @token)
        .update_all(progress.merge(lease_token: nil, lease_until: nil, updated_at: Time.current))
    end
  end
end
