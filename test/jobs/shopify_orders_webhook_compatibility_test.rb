require 'test_helper'
require 'minitest/mock'

class ShopifyOrdersWebhookCompatibilityTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  test 'single-order fallback fetches the full import snapshot including updated timestamp' do
    requested = nil
    imported = nil
    data = { 'id' => 101, 'created_at' => '2026-12-19T12:00:00Z', 'updated_at' => '2026-12-20T12:00:00Z' }
    Shopify::Orders.stub(:orders_session, :session) do
      ShopifyAPI::Order.stub(:find, ->(**options) { requested = options; data }) do
        Shopify::Orders.stub(:create_or_update_order_from_shopify, ->(payload) { imported = payload }) do
          OrdersUpdateJob.new.sync_single_order(shopify_order_id: '101')
        end
      end
    end
    assert_equal data, imported
    assert_equal '101', requested[:id]
    assert_equal :session, requested[:session]
    %w[id created_at updated_at customer line_items current_total_price current_total_discounts
      discount_codes note_attributes financial_status fulfillment_status cancelled_at fulfillments refunds].each do |field|
      assert_includes requested[:fields].split(','), field
    end
  end

  test 'customer repair cannot overwrite a link established while Shopify was responding' do
    order = Order.create!(shopify_order_id: '101')
    current_customer = Customer.create!(shopify_customer_id: '201', first_name: 'Atual')
    remote_customer = { 'id' => 202, 'first_name' => 'Antigo', 'updated_at' => '2026-12-20T12:00:00Z' }
    response = Struct.new(:customer).new(remote_customer)
    ShopifyAPI::Order.stub(:find, ->(**) { Order.find(order.id).update!(customer: current_customer); response }) do
      OrdersUpdateJob.new.send(:sync_customer_for_order, order, :session)
    end
    assert_equal current_customer.id, order.reload.customer_id
  end

  test 'customer repair fills missing link and preserves newer customer attributes' do
    order = Order.create!(shopify_order_id: '101')
    customer = Customer.create!(shopify_customer_id: '201', first_name: 'Nome atualizado',
      shopify_updated_at: Time.iso8601('2026-12-20T12:01:00Z'))
    response = Struct.new(:customer).new({ 'id' => 201, 'first_name' => 'Nome antigo', 'updated_at' => '2026-12-20T12:00:00Z' })
    ShopifyAPI::Order.stub(:find, response) do
      OrdersUpdateJob.new.send(:sync_customer_for_order, order, :session)
    end
    assert_equal customer.id, order.reload.customer_id
    assert_equal 'Nome atualizado', customer.reload.first_name
  end

  test 'polling retains customer enrichment outside the persistence lock' do
    request_transaction_open = nil
    payload = { 'id' => 101, 'created_at' => '2026-12-19T12:00:00Z', 'customer' => { 'id' => 201, 'first_name' => 'Resumo' } }
    initial_transactions = ActiveRecord::Base.connection.open_transactions
    Shopify::Orders.stub(:orders_session, :session) do
      ShopifyAPI::Customer.stub(:find, ->(**) {
        request_transaction_open = ActiveRecord::Base.connection.open_transactions
        { 'id' => 201, 'first_name' => 'Completo', 'email' => 'completo@example.test' }
      }) do
        result = Shopify::Orders.create_or_update_order_from_shopify(payload)
        assert_equal 'Completo', result.customer.first_name
        assert_equal 'completo@example.test', result.customer.email
      end
    end
    assert_equal initial_transactions, request_transaction_open
  end
end
