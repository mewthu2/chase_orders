# frozen_string_literal: true

module Shopify
  # Only background webhook reads and reconciliation use this budget. Existing
  # checkout, order and inventory traffic must never wait on this lock.
  class WebhookRest
    class Deferred < StandardError
      attr_reader :retry_at

      def initialize(retry_at)
        @retry_at = retry_at
        super('Shopify REST em espera')
      end
    end

    # This job did not use a request, so it keeps its failure budget.
    class Waiting < Deferred; end

    KEY = 'rest:shopify-webhooks'
    API_VERSION = '2026-07'.freeze
    INTERVAL = 0.5
    MAX_WAIT = 1.5

    class << self
      def get(path:, query:)
        reserve!
        response = ShopifyAPI::Clients::Rest::Admin.new(session: Orders.orders_session, api_version: API_VERSION).get(path: path, query: query)
        used, capacity = header(response, 'x-shopify-shop-api-call-limit').split('/').map(&:to_i)
        postpone(2) if capacity.to_i > 0 && used.to_i >= capacity * 0.75
        response
      rescue ShopifyAPI::Errors::HttpResponseError => error
        raise unless error.response.code.to_i == 429

        retry_at = postpone([header(error.response, 'retry-after').to_f, 2].max)
        raise Deferred.new(retry_at), cause: nil
      end

      private

      def header(response, name)
        return '' unless response.respond_to?(:headers)

        Array(response.headers&.find { |k, _| k.to_s.casecmp?(name) }&.last).first.to_s
      end

      # No I/O or sleep in a transaction. The reservation spans processes.
      def reserve!
        budget = MAX_WAIT
        loop do
          wait = with_gate do |gate|
            now = Time.current
            if gate.next_request_at && gate.next_request_at > now
              gate.next_request_at - now
            else
              gate.update!(next_request_at: now + INTERVAL)
              0
            end
          end
          return if wait.zero?
          raise Waiting.new(Time.current + wait) if wait > budget

          sleep(wait)
          budget -= wait
        end
      end

      def postpone(seconds)
        with_gate do |gate|
          until_time = Time.current + seconds
          gate.update!(next_request_at: until_time) if !gate.next_request_at || gate.next_request_at < until_time
          gate.next_request_at
        end
      end

      def with_gate
        ShopifyImportLock.transaction do
          ShopifyImportLock.insert_all([{ resource_key: KEY }])
          yield ShopifyImportLock.lock.find_by!(resource_key: KEY)
        end
      end
    end
  end
end
