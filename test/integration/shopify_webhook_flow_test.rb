require 'test_helper'
require 'webmock/minitest'
require 'base64'
require 'openssl'

class ShopifyWebhookFlowTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  self.fixture_table_names = []

  SECRET = 'test-only-shopify-flow-secret'.freeze
  ENV_KEYS = %w[SHOPIFY_WEBHOOKS_ENABLED SHOPIFY_WEBHOOK_SECRET SHOPIFY_WEBHOOK_SECRET_PREVIOUS].freeze
  ORDER_ID = '6100000099001'.freeze
  CUSTOMER_ID = '7100000099001'.freeze
  LINE_ID = '8100000099001'.freeze

  setup do
    @saved_env = ENV_KEYS.to_h { |key| [key, ENV[key]] }
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
    ENV['SHOPIFY_WEBHOOK_SECRET'] = SECRET
    ENV.delete('SHOPIFY_WEBHOOK_SECRET_PREVIOUS')
    @product = Product.create!(sku: 'SHOPIFY-WEBHOOK-FLOW-SKU')
  end

  teardown do
    @saved_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  test 'signed delivery imports order customer and items while duplicates and old events preserve newer state' do
    assert_kind_of ActiveJob::QueueAdapters::TestAdapter, ShopifyWebhookJob.queue_adapter
    initial = order_payload

    assert_difference ['ShopifyWebhookEvent.count', 'Order.count', 'Customer.count', 'OrderItem.count'], 1 do
      deliver_and_process(initial, delivery_id: 'flow-created', topic: 'orders/create')
    end
    order = Order.find_by!(shopify_order_id: ORDER_ID)
    customer = order.customer
    item = order.order_items.sole
    assert_equal CUSTOMER_ID, customer.shopify_customer_id.to_s
    assert_equal 'Cliente inicial', customer.first_name
    assert_equal 'flow@example.test', customer.email
    assert_equal 'pending', order.shopify_financial_status
    assert_equal BigDecimal('59.80'), order.current_total_price
    assert_equal Time.iso8601(initial['updated_at']), order.shopify_updated_at
    assert_equal LINE_ID, item.shopify_line_item_id.to_s
    assert_equal @product.id, item.product_id
    assert_equal 2, item.quantity
    assert_not item.canceled?
    local_ids = [order.id, customer.id, item.id]

    assert_no_difference ['ShopifyWebhookEvent.count', 'Order.count', 'Customer.count', 'OrderItem.count'] do
      deliver_and_process(initial, delivery_id: 'flow-created', topic: 'orders/create')
    end
    assert_equal local_ids, [order.reload.id, order.customer.id, order.order_items.sole.id]

    newer = order_payload('2026-12-20T12:05:00Z')
    newer['financial_status'] = 'partially_refunded'
    newer['fulfillment_status'] = 'partial'
    newer['cancelled_at'] = newer['updated_at']
    newer['current_total_price'] = '39.90'
    newer['customer']['first_name'] = 'Cliente atualizado'
    newer['line_items'].first['price'] = '19.95'
    newer['fulfillments'] = [{ 'id' => 9100000099001, 'status' => 'success', 'tracking_number' => 'TESTE-BR-123',
      'tracking_company' => 'Correios', 'updated_at' => newer['updated_at'] }]
    newer['refunds'] = [{ 'id' => 9200000099001, 'transactions' => [
      { 'id' => 9300000099001, 'kind' => 'refund', 'status' => 'success', 'amount' => '10.00' }
    ] }]

    assert_difference 'ShopifyWebhookEvent.count', 1 do
      assert_no_difference ['Order.count', 'Customer.count', 'OrderItem.count'] do
        deliver_and_process(newer, delivery_id: 'flow-updated', topic: 'orders/updated')
      end
    end
    assert_current_state(order, customer, item, newer)

    # A distinct delivery arrives after the update but describes an earlier
    # snapshot. It is acknowledged and processed without rolling records back.
    older = order_payload('2026-12-20T12:01:00Z')
    older['current_total_price'] = '1.00'
    older['line_items'].first['quantity'] = 0
    older['customer']['first_name'] = 'Nome antigo'
    assert_difference 'ShopifyWebhookEvent.count', 1 do
      assert_no_difference ['Order.count', 'Customer.count', 'OrderItem.count'] do
        deliver_and_process(older, delivery_id: 'flow-out-of-order', topic: 'orders/updated')
      end
    end
    assert_current_state(order, customer, item, newer)
    assert_equal local_ids, [order.id, customer.id, item.id]
    assert_equal %w[flow-created flow-out-of-order flow-updated],
      ShopifyWebhookEvent.where(delivery_id: %w[flow-created flow-updated flow-out-of-order]).order(:delivery_id).pluck(:delivery_id)
    assert_not_requested :any, %r{\Ahttps?://}
  end

  private

  def deliver_and_process(payload, delivery_id:, topic:)
    bytes = JSON.generate(payload)
    signature = Base64.strict_encode64(OpenSSL::HMAC.digest('SHA256', SECRET, bytes))
    perform_enqueued_jobs(only: ShopifyWebhookJob) do
      post shopify_webhooks_path, params: bytes, headers: {
        'CONTENT_TYPE' => 'application/json', 'X-Shopify-Hmac-Sha256' => signature,
        'X-Shopify-Shop-Domain' => 'chasebrasil.myshopify.com',
        'X-Shopify-Topic' => topic, 'X-Shopify-Webhook-Id' => delivery_id
      }
      assert_response :ok
    end
  end

  def order_payload(updated_at = '2026-12-20T12:00:00Z')
    {
      'id' => ORDER_ID.to_i, 'created_at' => '2026-12-19T10:00:00Z', 'updated_at' => updated_at,
      'financial_status' => 'pending', 'current_total_price' => '59.80', 'current_total_discounts' => '0.00',
      'note_attributes' => [], 'discount_codes' => [], 'fulfillment_status' => nil, 'cancelled_at' => nil,
      'refunds' => [], 'fulfillments' => [],
      'customer' => { 'id' => CUSTOMER_ID.to_i, 'first_name' => 'Cliente inicial', 'last_name' => 'Teste',
        'email' => 'flow@example.test', 'phone' => '+5511999990000', 'updated_at' => updated_at },
      'line_items' => [{ 'id' => LINE_ID.to_i, 'sku' => @product.sku, 'price' => '29.90', 'quantity' => 2 }]
    }
  end

  def assert_current_state(order, customer, item, newer)
    order.reload
    customer.reload
    item.reload
    assert_equal 'partially_refunded', order.shopify_financial_status
    assert_equal 'partial', order.shopify_fulfillment_status
    assert_equal Time.iso8601(newer['updated_at']), order.shopify_updated_at
    assert_equal Time.iso8601(newer['cancelled_at']), order.shopify_cancelled_at
    assert_equal BigDecimal('39.90'), order.current_total_price
    assert_equal BigDecimal('10.00'), order.shopify_refunded_amount
    assert_equal 'TESTE-BR-123', order.shopify_tracking.sole['tracking_number']
    assert_equal 'Cliente atualizado', customer.first_name
    assert_equal Time.iso8601(newer['customer']['updated_at']), customer.shopify_updated_at
    assert_equal 0, item.quantity
    assert_equal 2, item.shopify_original_quantity
    assert_equal BigDecimal('19.95'), BigDecimal(item.price)
    assert item.canceled?
  end
end
