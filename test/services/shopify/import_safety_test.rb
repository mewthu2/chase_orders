# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'webmock/minitest'

class ShopifyImportSafetyTest < ActiveJob::TestCase
  self.fixture_table_names = []
  STAMP = '2026-12-20T12:02:00Z'
  Response = Struct.new(:body)

  setup do
    @previous = ENV['SHOPIFY_WEBHOOKS_ENABLED']
    @client = { 'id' => 8301, 'first_name' => 'Teste', 'updated_at' => STAMP }
    @line = { 'id' => 8302, 'price' => '35.00', 'quantity' => 2, 'sku' => 'SAFE-8302' }
    @sale = { 'id' => 8303, 'created_at' => '2026-11-10T10:00:00Z', 'updated_at' => STAMP,
              'customer' => @client, 'financial_status' => 'paid', 'current_total_price' => '70.00',
              'line_items' => [@line] }
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
  end

  teardown { ENV['SHOPIFY_WEBHOOKS_ENABLED'] = @previous }

  test 'polling saves the sale with the receiver off despite a rejected customer write and the repair links it later' do
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'false'
    Shopify::Orders.stub(:customer_data_for_import, @client) do
      Shopify::CustomerImporter.stub(:call, ->(*) { raise ActiveRecord::RecordInvalid }) do
        2.times { assert Shopify::Orders.create_or_update_order_from_shopify(@sale) }
      end
    end
    sale = Order.sole
    assert_nil sale.customer_id
    assert sale.shopify_customer_repair_pending?
    assert_equal BigDecimal('70.00'), sale.current_total_price
    assert_equal 2, sale.order_items.sole.quantity
    ShopifyAPI::Order.stub(:find, Struct.new(:customer).new(@client)) do
      OrdersUpdateJob.new.send(:sync_customer_for_order, sale, :synthetic)
    end
    assert_equal '8301', sale.reload.customer.shopify_customer_id
    assert_not sale.shopify_customer_repair_pending?
  end

  test 'bad embedded date and conflicting local identities preserve the current customer' do
    linked = Customer.create!(shopify_customer_id: '8301', first_name: 'Original')
    order = Order.create!(shopify_order_id: '8303', customer: linked)
    Shopify::Orders.import_webhook_order!(@sale.merge('customer' => @client.merge('updated_at' => 'invalid')))
    assert order.reload.shopify_customer_repair_pending?
    assert_equal linked.id, order.customer_id
    Customer.create!(shopify_customer_id: 'gid://shopify/Customer/8301')
    Shopify::Orders.import_webhook_order!(@sale)
    assert_equal linked.id, order.reload.customer_id
    assert_equal 'Original', linked.reload.first_name
    assert_nil Shopify::Orders.import_webhook_order!(@sale.merge('id' => 8304)).customer_id
    assert_raises(Shopify::CustomerImporter::AmbiguousIdentity) { Shopify::CustomerImporter.call(@client) }
  end

  test 'long customer tags are stored intact and database errors still roll back sales' do
    tags = (1..100).map { |id| "test-#{id}" }.join(', ')
    order = Shopify::Orders.import_webhook_order!(@sale.merge('customer' => @client.merge('tags' => tags)))
    assert_equal tags, order.customer.tags
    Shopify::CustomerImporter.stub(:call, ->(*) { raise ActiveRecord::ConnectionNotEstablished }) do
      assert_raises(ActiveRecord::ConnectionNotEstablished) { Shopify::Orders.import_webhook_order!(@sale.merge('id' => 8320)) }
    end
    assert_equal 1, Order.count
  end

  test 'an incomplete payment keeps its receipt until a sufficiently new and paid snapshot exists' do
    event = ShopifyWebhookEvent.capture!(delivery_id: 'synthetic-payment', topic: 'orders/paid',
      payload: @sale.slice('id', 'updated_at', 'financial_status'))
    snapshots = [@sale.merge('updated_at' => '2026-12-20T12:01:00Z'), @sale.merge('financial_status' => 'pending'), @sale]
    Shopify::WebhookRest.stub(:get, ->(**) { Response.new({ 'order' => snapshots.shift }) }) do
      2.times do
        ShopifyWebhookJob.perform_now(event.id)
        assert_equal 'Shopify::WebhookPayload::IncompleteSnapshot', event.reload.error_code
        assert_not_nil event.payload
        assert_nil event.processed_at
        assert_empty Order.all
        travel_to event.next_attempt_at + 1.second
      end
      ShopifyWebhookJob.perform_now(event.id)
      assert event.reload.processed_at
      assert_nil event.payload
      assert_equal 'paid', Order.sole.shopify_financial_status
    end
  end

  test 'same-second order cannot wipe shipment or undo net quantity when fields are absent' do
    product = Product.create!(sku: @line['sku'])
    tracking = { 'id' => 8350, 'tracking_number' => 'SYNTHETIC', 'updated_at' => STAMP }
    order = Shopify::Orders.import_webhook_order!(@sale.merge('fulfillments' => [tracking], 'fulfillment_status' => 'fulfilled',
      'line_items' => [@line.merge('current_quantity' => 1)]))
    Shopify::Orders.import_webhook_order!(@sale.merge('fulfillments' => [], 'fulfillment_status' => nil,
      'line_items' => [@line.except('sku')]))
    assert_equal 'SYNTHETIC', order.reload.shopify_tracking.sole['tracking_number']
    assert_equal 'fulfilled', order.shopify_fulfillment_status
    item = order.order_items.sole
    assert_equal [1, 'SAFE-8302', product.id], [item.quantity, item.sku, item.product_id]
  end

  test 'a stale explicit quantity cannot reinstate removed units or inflate the total in a tie' do
    old = @sale.merge('line_items' => [@line.merge('current_quantity' => 2)])
    reduced = @sale.merge('current_total_price' => '35.00', 'line_items' => [@line.merge('current_quantity' => 1)])
    order = Shopify::Orders.import_webhook_order!(reduced)
    Shopify::Orders.import_webhook_order!(old)
    assert_equal BigDecimal('35'), order.reload.current_total_price
    assert_equal 1, order.order_items.sole.quantity
    Shopify::Orders.import_webhook_order!(old.merge('updated_at' => '2026-12-20T12:03:00Z'))
    assert_equal BigDecimal('70'), order.reload.current_total_price
    assert_equal 2, order.order_items.sole.quantity
  end

  test 'a local wait retains the last real attempt and rejects an expired worker' do
    event = ShopifyWebhookEvent.capture!(delivery_id: 'waiting', topic: 'orders/paid', payload: @sale.slice('id'))
    event.update!(attempts: 5)
    gate = ShopifyImportLock.create!(resource_key: Shopify::WebhookRest::KEY, next_request_at: 2.minutes.from_now)
    ShopifyWebhookJob.perform_now(event.id)
    assert_equal [6, 1, 'ShopifyRateLimited'], [event.reload.attempts, event.throttle_deferrals, event.error_code]
    assert_nil event.failed_at
    assert_operator event.next_attempt_at, :>=, gate.next_request_at
    travel_to event.next_attempt_at + 1.second
    Shopify::WebhookRest.stub(:get, Response.new({ 'order' => @sale })) do
      ShopifyWebhookJob.perform_now(event.id)
    end
    assert_equal 0, event.complete!(6)
    assert event.reload.processed_at
    assert_nil event.payload
    assert_equal 7, event.attempts
  end

  test 'a real 429 honors a long Shopify wait before attempting another read' do
    event = ShopifyWebhookEvent.capture!(delivery_id: 'throttled', topic: 'orders/paid', payload: @sale.slice('id'))
    stub_request(:get, %r{https://chasebrasil\.myshopify\.com/admin/api/[^/]+/orders/8303\.json})
      .to_return(status: 429, headers: { 'Content-Type' => 'application/json', 'Retry-After' => '120' },
        body: { errors: 'throttled' }.to_json)
    ShopifyWebhookJob.perform_now(event.id)
    assert_equal 'Shopify::WebhookRest::Deferred', event.reload.error_code
    assert_operator event.next_attempt_at, :>, 115.seconds.from_now
    assert_equal 0, event.throttle_deferrals
    assert_nil event.failed_at
  end

  test 'bad profiles are repaired in small batches without adding calls to the polling client' do
    6.times { |n| Order.create!(shopify_order_id: (8700 + n).to_s, shopify_customer_repair_pending: true) }
    ShopifyAPI::Order.stub(:find, ->(**) { flunk 'repair bypassed the background budget' }) do
      assert_enqueued_jobs 1, only: ShopifyCustomerRepairJob do
        OrdersUpdateJob.new.sync_customers_from_orders(batch_size: 40)
      end
    end
    calls = []
    get = lambda do |path:, query:|
      calls << path
      id = path.split('/').last
      raise ActiveRecord::RecordInvalid if id == '8700'
      Response.new({ 'order' => { 'id' => id, 'customer' => @client } })
    end
    Shopify::WebhookRest.stub(:get, get) do
      ShopifyCustomerRepairJob.perform_now
      assert_equal 5, calls.length
      assert_equal 4, Order.where.not(customer_id: nil).count
      assert_equal ['8705'], ShopifyCustomerRepairJob.due.pluck(:shopify_order_id)
      ShopifyCustomerRepairJob.perform_now
      assert_equal 6, calls.length
      assert_empty ShopifyCustomerRepairJob.due
      travel 16.minutes
      assert_equal ['8700'], ShopifyCustomerRepairJob.due.pluck(:shopify_order_id)
    end
  end

  test 'a pending repair preserves a buyer linked during the request and stops on a throttle' do
    other = Customer.create!(shopify_customer_id: '9000')
    sale = Order.create!(shopify_order_id: '8303', shopify_customer_repair_pending: true)
    second = Order.create!(shopify_order_id: '8304', shopify_customer_repair_pending: true)
    third = Order.create!(shopify_order_id: '8305', shopify_customer_repair_pending: true)
    get = lambda do |path:, query:|
      raise Shopify::WebhookRest::Waiting.new(2.minutes.from_now) unless path == 'orders/8303'
      sale.update!(customer: other)
      Response.new({ 'order' => @sale })
    end
    Shopify::WebhookRest.stub(:get, get) { ShopifyCustomerRepairJob.perform_now }
    assert_equal other, sale.reload.customer
    assert sale.shopify_customer_repair_pending?
    assert_operator second.reload.shopify_customer_repair_at, :>, 1.minute.from_now
    assert_nil third.reload.shopify_customer_repair_at
  end

  test 'a throttle postpones background reads across jobs and leaves the existing polling client untouched' do
    uri = %r{https://chasebrasil\.myshopify\.com/admin/api/2026-07/orders/8303\.json}
    request = stub_request(:get, uri).to_return(status: 429, headers: { 'Content-Type' => 'application/json', 'Retry-After' => '12' },
      body: { errors: 'throttled' }.to_json)
    2.times do
      assert_raises(Shopify::WebhookRest::Deferred) do
        Shopify::WebhookRest.get(path: 'orders/8303', query: { fields: 'id' })
      end
    end
    assert_requested request, times: 1
    assert_operator ShopifyImportLock.find_by!(resource_key: Shopify::WebhookRest::KEY).next_request_at, :>, 10.seconds.from_now
  end

  test 'reconciliation is paused with the receiver and bounds the number of follow-up pages' do
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'false'
    assert_no_enqueued_jobs { ShopifyReconciliationJob.schedule_safely }
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
    assert_enqueued_jobs(2, only: ShopifyReconciliationJob) { ShopifyReconciliationJob.schedule_safely }
    Shopify::Reconciliation.stub(:call, :more) do
      assert_enqueued_jobs(1) { ShopifyReconciliationJob.perform_now('orders', 2) }
      assert_no_enqueued_jobs { ShopifyReconciliationJob.perform_now('orders', 1) }
    end
  end
end
