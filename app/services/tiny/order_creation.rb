# frozen_string_literal: true

module Tiny
  # A committed receipt precedes all Shopify writes. No network activity is
  # performed under a row lock, including the call that creates the draft.
  class OrderCreation
    STORES = %w[bh_shopping lagoa_seca rj].freeze

    def self.blocked?(kind, tiny_id)
      return true unless STORES.include?(kind.to_s) && tiny_id.to_s.match?(/\A[1-9]\d*\z/)

      receipts = Attempt.where(tiny_order_id: tiny_id)
      receipts.where(kinds: :transfer_tiny_to_shopify_order, status: :processing,
        tracking: "kind:#{kind}|shopify_order_pending").exists? ||
        receipts.where(status: :success, requisition: OrderImport::CREATED)
          .where('tracking LIKE ?', "#{Attempt.sanitize_sql_like("kind:#{kind}|")}%").exists? ||
        Order.where(kinds: kind, tiny_order_id: tiny_id).where.not(shopify_order_id: [nil, '']).exists?
    end

    def initialize(kind, tiny_id)
      @kind = kind.to_s
      @tiny_id = Integer(tiny_id.to_s, 10)
      raise ArgumentError, 'Pedido Tiny inválido' unless STORES.include?(@kind) && @tiny_id.positive?
    end

    def run
      @attempt = ShopifyImportLock.with_order("tiny:#{@kind}:#{@tiny_id}") do
        next if self.class.blocked?(@kind, @tiny_id)

        Attempt.create!(kinds: :transfer_tiny_to_shopify_order, tiny_order_id: @tiny_id,
          status: :processing, tracking: "kind:#{@kind}|shopify_order_pending",
          classification: 'preparing_shopify_draft')
      end
      return unless @attempt

      yield self
    ensure
      if @attempt&.processing?
        if @submitted
          # The sale may exist already. Never expire this state on a timer.
          Rails.logger.warn "[Tiny] Verify Shopify order before retrying attempt=#{@attempt.id}"
        else
          @attempt.update!(status: :fail, classification: 'shopify_draft_failed')
        end
      end
    end

    def submit!(draft_order_id:, location_id:)
      raise ArgumentError, 'Criação não reservada' unless @attempt&.processing? && !@submitted

      @attempt.update!(classification: 'verify_shopify_order',
        params: { draft_order_id:, location_id: }.to_json)
      @submitted = true
      order = yield
      remote_id = Shopify::OrderImporter.remote_id(order.fetch('id'), 'Order')
      @attempt.update!(status: :success, requisition: OrderImport::CREATED, classification: nil,
        params: { shopify_order_id: order['id'], draft_order_id:, location_id: }.to_json,
        tracking: "kind:#{@kind}|shopify_order_id:#{remote_id}")
      order
    rescue ShopifyAPI::Errors::HttpResponseError => error
      # A rejection is retryable. A timeout, 5xx, or invalid response may
      # have occurred after the order was accepted and requires review.
      code = error.response.code.to_i
      if [400, 401, 403, 404, 422, 429].include?(code)
        @attempt.update!(status: :fail, classification: 'shopify_rejected', status_code: code.to_s)
      end
      raise
    end
  end
end
