require 'test_helper'
require 'webmock/minitest'

class ShopifyCustomerImporterTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  setup do
    @data = { 'id' => 201, 'first_name' => 'Ana', 'last_name' => 'Silva', 'email' => 'ana@example.test',
      'phone' => '+5511999999999', 'addresses' => [{ 'id' => 11, 'city' => 'Recife' }],
      'default_address' => { 'city' => 'Recife', 'province' => 'PE', 'address1' => 'Rua Um' },
      'created_at' => '2026-01-01T12:00:00Z', 'updated_at' => '2026-12-20T12:00:00Z' }
  end

  test 'partial customer update preserves omitted fields and supports explicit null' do
    customer = Shopify::Orders.import_webhook_customer!(@data)
    Shopify::Orders.import_webhook_customer!('id' => 201, 'first_name' => 'Ana Maria', 'phone' => nil,
      'default_address' => { 'city' => 'Olinda' }, 'updated_at' => '2026-12-20T12:01:00Z')
    assert_equal 'Ana Maria', customer.reload.first_name
    assert_equal 'Silva', customer.last_name
    assert_equal 'ana@example.test', customer.email
    assert_nil customer.phone
    assert_equal 'Olinda', customer.default_address_city
    assert_equal 'Rua Um', customer.default_address_address1
    assert_equal [{ 'id' => 11, 'city' => 'Recife' }], customer.addresses
    assert_not_requested :get, /shopify/
  end

  test 'older or undated embedded customer does not erase newer customer data' do
    customer = Shopify::Orders.import_webhook_customer!(@data)
    [@data.merge('first_name' => 'Antigo', 'updated_at' => '2026-12-20T11:00:00Z'),
      @data.except('updated_at').merge('first_name' => 'Sem data')].each do |data|
      Shopify::Orders.import_webhook_customer!(data)
      assert_equal 'Ana', customer.reload.first_name
    end
  end

  test 'GID and decimal identifiers refer to the same customer' do
    Shopify::Orders.import_webhook_customer!(@data)
    assert_no_difference 'Customer.count' do
      Shopify::Orders.import_webhook_customer!(@data.merge('id' => 'gid://shopify/Customer/201'))
    end
    assert_equal '201', Customer.sole.shopify_customer_id
  end

  test 'existing GID customer is reused when a numeric webhook arrives' do
    customer = Customer.create!(shopify_customer_id: 'gid://shopify/Customer/201')
    assert_no_difference 'Customer.count' do
      imported = Shopify::Orders.import_webhook_customer!(@data)
      assert_equal customer.id, imported.id
    end
    assert_equal 'Ana', customer.reload.first_name
  end

  test 'explicitly cleared address differs from an omitted address' do
    customer = Shopify::Orders.import_webhook_customer!(@data)
    Shopify::Orders.import_webhook_customer!('id' => 201, 'default_address' => nil, 'addresses' => [], 'updated_at' => '2026-12-20T12:01:00Z')
    assert_nil customer.reload.default_address_city
    assert_nil customer.default_address_address1
    assert_empty customer.addresses
  end

  test 'invalid customer data raises instead of reporting import success' do
    assert_raises(ArgumentError) { Shopify::Orders.import_webhook_customer!('id' => '') }
    assert_raises(ArgumentError) { Shopify::Orders.import_webhook_customer!(@data.merge('updated_at' => 'not-a-date')) }
    assert_empty Customer.all
  end
end
