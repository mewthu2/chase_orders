require 'test_helper'
require 'minitest/mock'
require 'webmock/minitest'

class ShopifyWebhookJobTest < ActiveJob::TestCase
  self.fixture_table_names = []
  STAMP = '2026-12-20T12:00:00Z'.freeze

  setup do
    @enabled = ENV['SHOPIFY_WEBHOOKS_ENABLED']
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
    @customer = { 'id' => 12345, 'first_name' => 'Teste', 'email' => 'sensitive@example.test',
                  'updated_at' => STAMP, 'unused' => 'unused-payload-field' }
    @order = { 'id' => 45678, 'created_at' => STAMP, 'updated_at' => STAMP, 'line_items' => [],
               'financial_status' => 'paid', 'current_total_price' => '31.25' }
  end

  teardown do
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = @enabled
  end

  test 'encrypted receipt is unique, minimized, only the id reaches the queue and success erases payload' do
    event = nil
    assert_enqueued_jobs 1, only: ShopifyWebhookJob, queue: 'shopify_orders' do
      event = capture
      assert_equal event.id, capture.id
    end
    assert_enqueued_with(job: ShopifyWebhookJob, args: [event.id])
    stored = ShopifyWebhookEvent.connection.select_value("SELECT payload FROM shopify_webhook_events WHERE id = #{event.id}")
    assert_not_includes stored, @customer['email']
    assert_includes event.reload.payload, @customer['email']
    assert_not_includes event.payload, 'unused-payload-field'
    assert_difference 'Customer.count', 1 do
      perform_enqueued_jobs
      ShopifyWebhookJob.perform_now(event.id)
    end
    assert_equal @customer['email'], Customer.find_by!(shopify_customer_id: '12345').email
    assert event.reload.processed_at
    assert_nil event.payload
    assert_equal 1, event.attempts
    assert_no_enqueued_jobs { assert_nil capture.payload }
  end

  test 'recovery repairs a lost enqueue after a grace period and respects pause' do
    event = ShopifyWebhookJob.stub(:perform_later, ->(*) { raise IOError, 'Redis unavailable' }) { capture }
    assert event.persisted?
    assert_equal 0, ShopifyWebhookEvent.recover!
    travel 3.minutes do
      ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'false'
      ShopifyWebhookJob.perform_now(event.id)
      assert_equal 0, event.reload.attempts
      assert_equal 0, ShopifyWebhookEvent.recover!
      ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
      assert_enqueued_with(job: ShopifyWebhookJob, args: [event.id]) { assert_equal 1, ShopifyWebhookEvent.recover! }
      perform_enqueued_jobs
      assert event.reload.processed_at
    end
  end

  test 'recovery stops at the first Redis outage without interrupting the polling job' do
    capture
    capture('customers/create')
    calls = 0
    travel 3.minutes do
      ShopifyWebhookJob.stub(:perform_later, ->(*) { calls += 1; raise IOError }) do
        assert_equal 0, ShopifyWebhookEvent.recover!
      end
      assert_equal 1, calls
      assert_equal 2, ShopifyWebhookEvent.recover!
    end
  end

  test 'a crashed final worker leaves an encrypted receipt for manual retry' do
    event = capture
    event.update!(attempts: 6, next_attempt_at: 1.minute.ago)
    assert_nil event.claim!
    assert event.reload.failed_at
    assert_equal 'WorkerLeaseExpired', event.error_code
    assert event.payload.present?
  end

  test 'an expired worker cannot complete a newer attempt' do
    event = capture
    first = event.claim!
    assert_equal 1, first
    assert_nil event.claim!
    travel 6.minutes do
      current = event.claim!
      assert_equal 2, current
      event.complete!(first)
      assert_nil event.reload.processed_at
      assert event.payload.present?
      event.complete!(current)
      assert event.reload.processed_at
      assert_nil event.payload
    end
  end

  test 'bounded retries retain only error class and manual replay recovers the receipt' do
    event = capture
    clear_enqueued_jobs
    assert_raises(ArgumentError) { event.retry_failed! }
    Shopify::WebhookPayload.stub(:import!, ->(*) { raise IOError, 'sensitive@example.test' }) do
      6.times do |index|
        travel_to(event.reload.next_attempt_at + 1.second)
        assert_enqueued_jobs(index < 5 ? 1 : 0, only: ShopifyWebhookJob) { ShopifyWebhookJob.perform_now(event.id) }
        assert_equal 'IOError', event.reload.error_code
        assert_equal index + 1, event.attempts
        ShopifyWebhookJob.perform_now(event.id)
        assert_equal index + 1, event.reload.attempts
      end
    end
    assert event.failed_at
    assert event.payload.present?
    assert_equal 0, ShopifyWebhookEvent.recover!
    clear_enqueued_jobs
    assert_enqueued_jobs(1) { event.retry_failed! }
    perform_enqueued_jobs
    assert event.reload.processed_at
    assert_nil event.error_code
    assert_nil event.failed_at
    assert_nil event.payload
    assert_raises(ArgumentError) { event.retry_failed! }
  end

  test 'refund and fulfillment events retrieve only the referenced order and replace absolute totals' do
    @order['refunds'] = [{ 'id' => 78, 'transactions' => [
      { 'id' => 908, 'amount' => '9.25', 'kind' => 'refund', 'status' => 'success' }
    ] }]
    @order['fulfillments'] = [{ 'id' => 78, 'tracking_number' => 'tracking-001', 'updated_at' => STAMP }]
    request = stub_resource('orders/45678', order: @order)
    %w[refunds/create fulfillments/create fulfillments/update].each do |topic|
      event = capture(topic, { 'id' => 78, 'order_id' => 45678, 'gateway' => 'unused' })
      assert_equal({ 'id' => 78, 'order_id' => 45678 }, JSON.parse(event.payload))
      ShopifyWebhookJob.perform_now(event.id)
      assert event.reload.processed_at, event.error_code
    end
    assert_requested request, times: 3
    order = Order.where(shopify_order_id: '45678').sole
    assert_equal BigDecimal('9.25'), order.shopify_refunded_amount
    assert_equal 'tracking-001', order.shopify_tracking.sole['tracking_number']
  end

  test 'incomplete order and customer use their own snapshots' do
    order_request = stub_resource('orders/45678', order: @order)
    customer_request = stub_resource('customers/12345', customer: @customer)
    capture('orders/paid', { 'id' => 45678 })
    capture('customers/create', { 'id' => 12345 })
    perform_enqueued_jobs(at: 5.seconds.from_now)
    assert_requested order_request, times: 1
    assert_requested customer_request, times: 1
    assert_equal 'paid', Order.find_by!(shopify_order_id: '45678').shopify_financial_status
    assert_equal 'Teste', Customer.find_by!(shopify_customer_id: '12345').first_name
  end

  test 'missing refund or a different order in the API response is retried without touching sales' do
    stub_resource('orders/45678', order: @order)
    event = capture('refunds/create', { 'id' => 78, 'order_id' => 45678 })
    assert_no_difference 'Order.count' do
      ShopifyWebhookJob.perform_now(event.id)
      assert_equal 'Shopify::WebhookPayload::IncompleteSnapshot', event.reload.error_code
      stub_resource('orders/45678', order: @order.merge('id' => 789))
      travel_to(event.next_attempt_at + 1.second) { ShopifyWebhookJob.perform_now(event.id) }
      assert_equal 2, event.reload.attempts
      assert_equal 'Shopify::WebhookPayload::IncompleteSnapshot', event.error_code
    end
  end

  test 'a failed recovery does not block the scheduled import or its customer repair' do
    calls = []
    job = OrdersUpdateJob.new
    ShopifyWebhookEvent.stub(:recover!, -> { raise IOError }) do
      Shopify::Orders.stub(:sync_shopify_orders_to_rails, ->(**options) { calls << options }) do
        job.stub(:sync_customers_from_orders, ->(options) { calls << options }) do
          job.sync_shopify_orders_routine({})
        end
      end
    end
    assert_equal [{ limit: 250, status: 'any', time_range: :last_3_hours, from_date: nil }, { batch_size: 50 }], calls
  end

  private

  def capture(topic = 'customers/update', payload = @customer)
    ShopifyWebhookEvent.capture!(delivery_id: topic.tr('/', '-'), topic: topic, payload: payload)
  end

  def stub_resource(path, body)
    stub_request(:get, %r{\Ahttps://chasebrasil\.myshopify\.com/admin/api/[^/]+/#{path}(?:\.json)?\?fields=})
      .to_return(status: 200, body: body.to_json, headers: { 'Content-Type' => 'application/json' })
  end
end
