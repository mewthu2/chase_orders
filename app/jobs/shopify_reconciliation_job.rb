# frozen_string_literal: true

class ShopifyReconciliationJob < ApplicationJob
  queue_as :shopify_orders

  def self.schedule_safely
    return unless ShopifyWebhookEvent.enabled?

    %w[orders customers].each do |resource|
      perform_later(resource)
    rescue StandardError => error
      Rails.logger.warn "[Shopify] Reconciliation enqueue #{resource}: #{error.class.name}"
    end
  end

  # Bound each chain. Subsequent runs resume at the persisted cursor.
  def perform(resource, pages_left = 10)
    result = Shopify::Reconciliation.call(resource)
    self.class.set(wait: 3.seconds).perform_later(resource, pages_left - 1) if result == :more && pages_left > 1
  rescue Shopify::Reconciliation::Failure => error
    Rails.logger.warn "[Shopify] Reconciliation pending: #{error.message}"
    # The next scheduled run retries the unconfirmed page.
  end
end
