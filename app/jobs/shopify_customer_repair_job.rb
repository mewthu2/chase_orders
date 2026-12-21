# frozen_string_literal: true

class ShopifyCustomerRepairJob < ApplicationJob
  queue_as :shopify_orders
  BATCH_SIZE = 5
  COOLDOWN = 15.minutes

  def self.schedule_safely
    perform_later if due.exists?
  rescue StandardError => error
    Rails.logger.warn "[Shopify] Customer repair scheduling: #{error.class.name}"
  end

  def self.due
    Order.where(shopify_customer_repair_pending: true).where.not(shopify_order_id: nil)
         .where('shopify_customer_repair_at IS NULL OR shopify_customer_repair_at <= ?', Time.current)
  end

  def perform
    return unless ShopifyWebhookEvent.enabled?

    self.class.due.order(:shopify_customer_repair_at, :id).limit(BATCH_SIZE).each do |order|
      # Reserve individually. A throttled first read must not delay the rest.
      next unless self.class.due.where(id: order.id).update_all(shopify_customer_repair_at: COOLDOWN.from_now) == 1

      remote_id = Shopify::OrderImporter.remote_id(order.shopify_order_id, 'Order')
      ShopifyWebhookEvent.without_payload_logs do
        data = Shopify::WebhookRest.get(path: "orders/#{remote_id}", query: { fields: 'id,customer' }).body.fetch('order')
        raise Shopify::WebhookPayload::IncompleteSnapshot unless data.fetch('id').to_s == remote_id
        next unless data['customer'].is_a?(Hash) && data['customer']['id'].present?

        self.class.link!(order, remote_id, data.fetch('customer'))
      end
    rescue Shopify::WebhookRest::Deferred => error
      Order.where(id: order.id, shopify_customer_repair_pending: true).update_all(shopify_customer_repair_at: error.retry_at)
      break
    rescue StandardError => e
      Rails.logger.warn "[Shopify] Pending customer repair order=#{order.id} error=#{e.class.name}"
    end
  end

  def self.link!(order, remote_id, customer_data)
    customer = Shopify::Orders.import_webhook_customer!(customer_data)
    # Never replace a different buyer linked during the HTTP request.
    ShopifyImportLock.with_order(remote_id) do
      order.reload(lock: true)
      next if order.reconciled_into_order_id.present?
      next unless Shopify::OrderImporter.remote_id(order.shopify_order_id, 'Order') == remote_id
      next if order.customer_id && order.customer_id != customer.id

      order.update!(customer_id: customer.id, shopify_customer_repair_pending: false, shopify_customer_repair_at: nil)
    end
  end
end
