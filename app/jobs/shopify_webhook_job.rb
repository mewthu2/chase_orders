# frozen_string_literal: true

class ShopifyWebhookJob < ApplicationJob
  queue_as :shopify_orders

  def perform(event_id)
    return unless ShopifyWebhookEvent.enabled?

    event = ShopifyWebhookEvent.find_by(id: event_id)
    attempt = event&.claim!
    return unless attempt

    begin
      ShopifyWebhookEvent.without_payload_logs do
        Shopify::WebhookPayload.import!(event.topic, JSON.parse(event.payload))
        event.complete!(attempt)
      end
    rescue Shopify::WebhookRest::Waiting => error
      event.defer!(attempt, error.retry_at)
    rescue StandardError => error
      # Never forward API responses, payloads or exception messages to Sidekiq.
      event.record_failure!(attempt, error)
    end
  end
end
