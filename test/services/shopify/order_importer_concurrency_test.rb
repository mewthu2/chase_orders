require 'test_helper'
require 'timeout'

class ShopifyOrderImporterConcurrencyTest < ActiveSupport::TestCase
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    @order_ids = Array.new(2) { (90_000_000_000 + SecureRandom.random_number(9_000_000_000)).to_s }
    @customer_id = (90_000_000_000 + SecureRandom.random_number(9_000_000_000)).to_s
    @threads = []
  end

  teardown do
    @threads.each { |thread| thread.kill if thread.alive? }
    @threads.each(&:join)
    orders = Order.where(shopify_order_id: @order_ids)
    OrderItem.where(order_id: orders.select(:id)).delete_all
    orders.delete_all
    Customer.where(shopify_customer_id: @customer_id).delete_all
    ShopifyImportLock.where(resource_key: @order_ids.map { |id| "order:#{id}" } + ["customer:#{@customer_id}"]).delete_all
  end

  test 'simultaneous polling and webhook inserts create one order and retain the newest snapshot' do
    newest = payload(@order_ids.first, '2026-12-20T12:01:00Z', '20.00')
    older = payload(@order_ids.first, '2026-12-20T12:00:00Z', '10.00')
    concurrently(
      -> { Shopify::Orders.import_webhook_order!(newest) },
      -> { raise 'Polling failed' unless Shopify::Orders.create_or_update_order_from_shopify(older) }
    )
    order = Order.where(shopify_order_id: @order_ids.first).sole
    assert_equal BigDecimal('20.00'), order.current_total_price
    assert_equal 1, order.order_items.count
    assert_equal '20.0', order.order_items.sole.price
  end

  test 'different orders sharing a customer cannot create duplicate customers or regress its data' do
    newest = payload(@order_ids.first, '2026-12-20T12:01:00Z', '20.00')
    newest['customer'] = { 'id' => @customer_id, 'first_name' => 'Nome novo', 'updated_at' => '2026-12-20T12:01:00Z' }
    older = payload(@order_ids.second, '2026-12-20T12:00:00Z', '10.00')
    older['customer'] = { 'id' => @customer_id, 'first_name' => 'Nome antigo', 'updated_at' => '2026-12-20T12:00:00Z' }
    concurrently(
      -> { import_with_deadlock_retry(newest) },
      -> { import_with_deadlock_retry(older) }
    )
    customer = Customer.where(shopify_customer_id: @customer_id).sole
    assert_equal 'Nome novo', customer.first_name
    assert_equal [customer.id], Order.where(shopify_order_id: @order_ids).distinct.pluck(:customer_id)
    assert_equal 2, Order.where(shopify_order_id: @order_ids).count
  end

  private

  def payload(id, updated_at, amount)
    { 'id' => id, 'created_at' => '2026-12-19T12:00:00Z', 'updated_at' => updated_at,
      'current_total_price' => amount,
      'line_items' => [{ 'id' => id, 'sku' => nil, 'price' => amount, 'quantity' => 1 }] }
  end

  def concurrently(*operations)
    ready = Queue.new
    start = Queue.new
    errors = Queue.new
    @threads = operations.map do |operation|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          operation.call
        end
      rescue StandardError => error
        errors << error
      end
    end
    Timeout.timeout(20) do
      operations.size.times { ready.pop }
      operations.size.times { start << true }
      @threads.each(&:join)
    end
    raise errors.pop unless errors.empty?
  end

  # MySQL can detect a deadlock between two different first inserts into the
  # same index gap. Retry the entire transaction just as the webhook job does.
  def import_with_deadlock_retry(data)
    attempts = 0
    begin
      Shopify::Orders.import_webhook_order!(data)
    rescue ActiveRecord::Deadlocked
      attempts += 1
      raise if attempts >= 3
      retry
    end
  end
end
