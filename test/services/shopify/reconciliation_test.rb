# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'webmock/minitest'

class ShopifyReconciliationTest < ActiveJob::TestCase
  self.fixture_table_names = []
  Page = Struct.new(:body, :next_page_info)
  Reconcile = Shopify::Reconciliation
  Cursor = ShopifyReconciliationCursor

  setup do
    @previous = ENV['SHOPIFY_WEBHOOKS_ENABLED']
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
    travel_to Time.utc(2026, 12, 21, 12)
    @end = Time.utc(2026, 12, 21, 11, 58)
    @stamp = (@end - 1.minute).iso8601
    @order = { 'id' => 901, 'created_at' => '2026-11-07T10:00:00Z', 'updated_at' => @stamp,
               'financial_status' => 'refunded', 'line_items' => [], 'current_total_price' => '0.00' }
    @customer = { 'id' => 912, 'first_name' => 'Teste', 'updated_at' => @stamp,
                  'tags' => 'VIP', 'orders_count' => 3, 'total_spent' => '510.25' }
  end

  teardown { ENV['SHOPIFY_WEBHOOKS_ENABLED'] = @previous }

  test 'disabled reconciliation never creates cursors or consults the shop' do
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'false'
    assert_equal :paused, Reconcile.call('orders')
    assert_equal :paused, Reconcile.call('customers')
    assert_raises(ArgumentError) { Reconcile.call('products') }
    assert_empty Cursor.all
    assert_not_requested :any, %r{https?://}
  end

  test 'old sales and customer summaries are repaired by update time outside the cursor transaction' do
    order = Order.create!(shopify_order_id: '901', shopify_financial_status: 'paid', shopify_updated_at: 7.days.ago)
    customer = Customer.create!(shopify_customer_id: '912', first_name: 'Teste', shopify_updated_at: @stamp)
    depth = Cursor.connection.open_transactions
    requests = []
    api = lambda do |path:, query:|
      requests << [path, query, Cursor.connection.open_transactions]
      Page.new({ path => [path == 'orders' ? @order : @customer] })
    end
    Shopify::WebhookRest.stub(:get, api) do
      %w[orders customers].each do |resource|
        assert_equal :complete, Reconcile.call(resource)
        assert_equal :current, Reconcile.call(resource)
        assert_equal @end, cursor(resource).completed_at
        assert_nil cursor(resource).window_end
      end
    end
    assert_equal %w[orders customers], requests.map(&:first)
    requests.each do |_resource, query, transaction_count|
      assert_equal depth, transaction_count
      assert_equal (@end - 24.hours).iso8601, query[:updated_at_min]
      assert_equal @end.iso8601, query[:updated_at_max]
      assert_not query.key?(:created_at_min)
      assert_equal 50, query[:limit]
    end
    assert_equal 'any', requests.first[1][:status]
    assert_nil requests.last[1][:status]
    assert_includes requests.last[1][:fields].split(','), 'orders_count'
    assert_equal 'refunded', order.reload.shopify_financial_status
    assert_equal 'VIP', customer.reload.tags
    assert_equal 3, customer.orders_count
    assert_equal BigDecimal('510.25'), customer.total_spent
    assert_not_requested :any, %r{https?://}
  end

  test 'one page at a time, frozen upper bound, opaque continuation and overlap without drift' do
    queries = []
    pages = [Page.new({ 'orders' => [@order] }, 'next-page'), Page.new({ 'orders' => [@order] }),
             Page.new({ 'orders' => [] })]
    Shopify::WebhookRest.stub(:get, ->(path:, query:) { queries << query; pages.shift }) do
      assert_equal :more, Reconcile.call('orders')
      assert_nil cursor.completed_at
      assert_equal 'next-page', cursor.page_info
      assert_equal @end, cursor.window_end

      travel 10.minutes
      assert_equal :complete, Reconcile.call('orders')
      assert_equal @end, cursor.completed_at
      assert_nil cursor.page_info
      assert_nil cursor.lease_token
      assert_equal :complete, Reconcile.call('orders')
    end
    assert_equal 3, queries.size
    assert_equal({ page_info: 'next-page', limit: 50 }, queries[1])
    assert_equal (@end - 5.minutes).iso8601, queries[2][:updated_at_min]
    assert_equal (@end + 10.minutes).iso8601, queries[2][:updated_at_max]
    assert_equal 1, Order.where(shopify_order_id: '901').count
  end

  test 'long outages advance in bounded windows and retries never skip failed pages' do
    before = @end - 4.days
    Cursor.create!(resource: 'orders', completed_at: before)
    first = Page.new({ 'orders' => [@order] }, 'continue-here')
    Shopify::WebhookRest.stub(:get, first) { assert_equal :more, Reconcile.call('orders') }
    assert_equal before + 24.hours, cursor.window_end

    [->(**) { raise IOError, 'private-content' },
     ->(**) { Page.new({ 'orders' => [@order.except('updated_at')] }) },
     ->(**) { Page.new({ 'orders' => [@order.except('id')] }) },
     ->(**) { Page.new({ 'orders' => [@order] }, 'continue-here') },
     ->(**) { Page.new({ 'orders' => nil }) }].each do |api|
      Shopify::WebhookRest.stub(:get, api) do
        error = assert_raises(Reconcile::Failure) { Reconcile.call('orders') }
        assert_not_includes error.message, 'private-content'
        assert_nil error.cause
      end
      assert_equal before, cursor.completed_at
      assert_equal 'continue-here', cursor.page_info
      assert_nil cursor.lease_token
    end

    Shopify::WebhookRest.stub(:get, Page.new({ 'orders' => [] })) do
      assert_equal :complete, Reconcile.call('orders')
      assert_equal before + 24.hours, cursor.completed_at
    end
  end

  test 'lock ownership survives a late reply and crashed leases expire' do
    Cursor.create!(resource: 'orders', lease_token: 'busy', lease_until: 1.minute.from_now)
    assert_equal :busy, Reconcile.call('orders')
    travel 2.minutes
    takeover = lambda do |**|
      cursor.update!(lease_token: 'new-owner', lease_until: 5.minutes.from_now)
      Page.new({ 'orders' => [] })
    end
    Shopify::WebhookRest.stub(:get, takeover) do
      assert_raises(Reconcile::Failure) { Reconcile.call('orders') }
    end
    assert_equal 'new-owner', cursor.lease_token
    assert_nil cursor.completed_at
  end

  test 'isolates a rejected local record using a durable receipt and keeps the other customers moving' do
    Customer.create!(shopify_customer_id: '912')
    Customer.create!(shopify_customer_id: 'gid://shopify/Customer/912')
    page = Page.new({ 'customers' => [@customer, @customer.merge('id' => 913)] })
    Shopify::WebhookRest.stub(:get, page) do
      assert_enqueued_jobs 1, only: ShopifyWebhookJob do
        assert_equal :complete, Reconcile.call('customers')
        travel 1.minute
        assert_equal :complete, Reconcile.call('customers')
      end
    end
    event = ShopifyWebhookEvent.where(topic: 'customers/update').sole
    assert_match(/\Areconcile-customers-/, event.delivery_id)
    assert_equal 912, JSON.parse(event.payload).fetch('id')
    assert_equal 'VIP', Customer.find_by!(shopify_customer_id: '913').tags
    assert_equal @end + 1.minute, cursor('customers').completed_at
  end

  test 'incomplete summary, database failure and broken receipt never consume the customer page' do
    Shopify::WebhookRest.stub(:get, Page.new({ 'customers' => [@customer.except('orders_count')] })) do
      assert_raises(Reconcile::Failure) { Reconcile.call('customers') }
    end
    Shopify::WebhookRest.stub(:get, Page.new({ 'customers' => [@customer] })) do
      Shopify::Orders.stub(:import_webhook_customer!, ->(*) { raise ActiveRecord::Deadlocked, 'db failed' }) do
        assert_raises(Reconcile::Failure) { Reconcile.call('customers') }
      end
      Shopify::Orders.stub(:import_webhook_customer!, ->(*) { raise ActiveRecord::RecordInvalid }) do
        ShopifyWebhookEvent.stub(:capture!, ->(**) { raise IOError }) do
          assert_raises(Reconcile::Failure) { Reconcile.call('customers') }
        end
      end
    end
    assert_nil cursor('customers').completed_at
    assert_nil cursor('customers').lease_until
    assert_empty ShopifyWebhookEvent.all
  end

  test 'one oversized field is kept for repair without starving later customers' do
    page = Page.new({ 'customers' => [@customer.merge('first_name' => 'Z' * 300), @customer.merge('id' => 914)] })
    Shopify::WebhookRest.stub(:get, page) do
      assert_equal :complete, Reconcile.call('customers')
    end
    assert_equal 912, JSON.parse(ShopifyWebhookEvent.sole.payload).fetch('id')
    assert_equal 'VIP', Customer.find_by!(shopify_customer_id: '914').tags
    assert_equal @end, cursor('customers').completed_at
  end

  private

  def cursor(resource = 'orders')
    Cursor.find_by!(resource: resource)
  end
end
