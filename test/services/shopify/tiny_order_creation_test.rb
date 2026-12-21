# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'timeout'

class TinyOrderCreationTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  setup do
    @kind = 'bh_shopping'
    @tiny = 377_102
  end

  test 'an uncertain POST stays blocked across retries without stopping another store' do
    client = Object.new
    calls = []
    client.define_singleton_method(:get) do |path:|
      Struct.new(:body).new({ 'draft_order' => { 'total_price' => '10.00', 'line_items' => [] } })
    end
    client.define_singleton_method(:post) do |path:, body:, tries:|
      calls << [path, tries]
      raise Timeout::Error
    end
    ShopifyAPI::Clients::Rest::Admin.stub(:new, client) do
      assert_raises(Timeout::Error) do
        guard.run do |creation|
          CreateShopifyOrdersFromTinyJob.new.complete_draft_order_rest(
            creation:, session: nil, draft_order_id: '921', location_id: '2', tiny_order_id: @tiny,
            kind: @kind, pedido: { 'data_pedido' => '20/12/2026' }
          )
        end
      end
    end
    assert_equal [['orders.json', 1]], calls
    assert_nil guard.run { flunk 'second draft after timeout' }
    assert_nil CreateShopifyOrdersFromTinyJob.new.perform(@kind, @tiny)
    assert_not Tiny::Orders.should_process_order?({ 'id' => @tiny, 'situacao' => 'Entregue' }, @kind)
    assert_not Tiny::OrderCreation.blocked?('rj', @tiny)
    assert_equal 'verify_shopify_order', Attempt.where(tiny_order_id: @tiny, status: :processing).sole.classification
  end

  test 'a failed draft may be retried but a confirmed sale may not' do
    guard.run { nil }
    assert_not Tiny::OrderCreation.blocked?(@kind, @tiny)
    guard.run { |creation| creation.submit!(draft_order_id: 101, location_id: 1) { { 'id' => 903 } } }
    assert_nil guard.run { flunk 'created twice' }
    assert_equal 1, Attempt.where(status: :success, tiny_order_id: @tiny).count
  end

  test 'manual replay uses the exact receipt, keeps history and never calls Shopify creation' do
    other = Order.create!(tiny_order_id: @tiny, kinds: 'rj')
    receipt('rj', 19031)
    receipt(@kind, 903)
    assert_no_difference 'Attempt.count' do
      CreateShopifyOrdersFromTinyJob.stub(:perform_now, ->(*) { flunk 'replay created another remote sale' }) do
        2.times { Attempt.retrigger_shopify_order('gid://shopify/Order/903') }
        assert_nil Attempt.retrigger_shopify_order('90')
        assert_nil Attempt.retrigger_shopify_order('invalid')
      end
    end
    assert_nil other.reload.shopify_order_id
    assert_equal '903', Order.where(kinds: @kind, tiny_order_id: @tiny).sole.shopify_order_id
    assert_equal 2, Order.where(tiny_order_id: @tiny).count
  end

  test 'ambiguous manual replay and malformed legacy links do not modify any order' do
    receipt('rj', 903)
    receipt(@kind, 903)
    assert_no_difference 'Order.count' do
      assert_nil Attempt.retrigger_shopify_order(903)
    end
    order = Order.create!(tiny_order_id: @tiny, kinds: @kind, shopify_order_id: 'invalid')
    assert_nil Tiny::OrderImport.call(@kind, { 'id' => @tiny }, [])
    assert_equal 'invalid', order.reload.shopify_order_id
    order.update!(shopify_order_id: '')
    assert_equal '903', Tiny::OrderImport.call(@kind, { 'id' => @tiny }, []).shopify_order_id
  end

  private

  def guard = Tiny::OrderCreation.new(@kind, @tiny)

  def receipt(kind, id)
    Attempt.create!(status: :success, kinds: :transfer_tiny_to_shopify_order, tiny_order_id: @tiny,
      requisition: Tiny::OrderImport::CREATED, tracking: "kind:#{kind}|shopify_order_id:#{id}")
  end
end

class TinyOrderCreationConcurrencyTest < ActiveSupport::TestCase
  self.fixture_table_names = []
  self.use_transactional_tests = false

  test 'a second worker cannot create another sale while the first POST is in flight' do
    tiny_id = 1_300_000_000 + SecureRandom.random_number(500_000_000)
    started = Queue.new
    release = Queue.new
    worker = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Tiny::OrderCreation.new('rj', tiny_id).run do |creation|
          creation.submit!(draft_order_id: 144, location_id: 7) do
            started << true
            release.pop
            { 'id' => 505_811 }
          end
        end
      end
    end
    Timeout.timeout(15) do
      started.pop
      assert_nil Tiny::OrderCreation.new('rj', tiny_id).run { flunk 'second worker entered' }
      release << true
      assert_equal 505_811, worker.value.fetch('id')
      assert_equal 1, Attempt.where(tiny_order_id: tiny_id, status: :success).count
    end
  ensure
    release << true
    worker.join(5)
    worker.kill.join if worker.alive?
    Attempt.where(kinds: :transfer_tiny_to_shopify_order, tiny_order_id: tiny_id).delete_all
    ShopifyImportLock.where(resource_key: "order:tiny:rj:#{tiny_id}").delete_all
  end
end
