# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require_relative '../../support/cashback_factory'
require_relative '../../support/whatsapp_shopify'

class ShopifyIdentityCompatibilityTest < ActiveSupport::TestCase
  include CashbackFactory
  include WhatsappShopify
  self.fixture_table_names = []

  test 'cashback uses one canonical GID and still checks both owners' do
    @customer = Customer.create!(shopify_customer_id: 'gid://shopify/Customer/123')
    @gateway = CashbackFactory::FakeCashbackGateway.new
    @gateway.nodes['MTZA'] = cashback_node('MTZA', '1')
    @gateway.nodes['MTZB'] = cashback_node('MTZB', '2')
    assert_equal 'gid://shopify/Customer/123', preview[:customer_gid]
    @gateway.nodes['MTZB']['codeDiscount']['context']['customers'] = [{ 'id' => OTHER }]
    assert_raises(Cashback::Preview::Error) { preview(ownership_confirmed: true) }
    assert_empty @gateway.writes
  end

  test 'individual and segment coupons use the same owner in either format' do
    customer = Customer.create!(shopify_customer_id: GID)
    service = CustomerCouponEligibilityService.allocate
    queries = []
    client = Object.new
    client.define_singleton_method(:post) do |path:, body:|
      queries << body.dig(:variables, :customerId)
      payload = if body[:variables]
        { 'customerSegmentMembership' => { 'memberships' => [{ 'segmentId' => 's1', 'isMember' => true }] } }
      else
        edges = [{ 'customers' => [{ 'id' => GID }] }, { 'customers' => [{ 'id' => OTHER }] },
                 { 'segments' => [{ 'id' => 's1', 'name' => 'Grupo' }] }].each_with_index.map do |selection, index|
          { 'node' => { 'id' => index.to_s,
                        'codeDiscount' => { '__typename' => 'DiscountCodeBasic', 'customerSelection' => selection } } }
        end
        { 'codeDiscountNodes' => { 'edges' => edges, 'pageInfo' => { 'hasNextPage' => false } } }
      end
      Struct.new(:body).new({ 'data' => payload })
    end
    service.instance_variable_set(:@client, client)
    [GID, '42'].each do |value|
      customer.update!(shopify_customer_id: value)
      assert_equal %w[0 2], service.eligible_coupons_for(customer).pluck(:node_id)
    end
    assert_equal [nil, GID, nil, GID], queries
  end

  test 'invalid and ambiguous identities cannot select an owner or mutate coupons' do
    [nil, '', '0', '42x', 'gid://shopify/Order/42', 'gid://shopify/Customer/042',
     "gid://shopify/Customer/#{GID}"].each do |value|
      assert_nil Shopify::CustomerIdentity.gid(value)
      refute Shopify::CustomerIdentity.same?(value, value)
    end
    @customer = Customer.create!(shopify_customer_id: '42')
    Customer.create!(shopify_customer_id: GID)
    @gateway = CashbackFactory::FakeCashbackGateway.new
    assert_nil Shopify::CustomerIdentity.unique_local('42')
    assert_nil Shopify::CustomerIdentity.unique_local(GID, scope: Customer.lock)
    assert_raises(ArgumentError) { CustomerCouponEligibilityService.allocate.eligible_coupons_for(@customer) }
    assert_raises(Cashback::Preview::Error) { preview(ownership_confirmed: true) }
    assert_empty @gateway.writes
  end

  test 'confirmed WhatsApp owner survives an equivalent format but never an owner change' do
    shopify_fixtures
    contact = Whatsapp::Contact.new(phone: '+5511988887777', provider_jid: '5511988887777@s.whatsapp.net')
    contact.customer = Customer.create!(shopify_customer_id: GID)
    contact.confirmed_shopify_customer_id = '42'
    assert Shopify::CustomerIdentity.same?(contact.confirmed_shopify_customer_id, GID)
    Rails.stub(:cache, ActiveSupport::Cache::MemoryStore.new) do
      result = Whatsapp::ShopifyContext.new(contact, graphql: method(:graphql)).call(use_confirmation: true)
      assert_equal :matched, result[:state]
      assert result[:identity_confirmed]
      assert_equal GID, @queries.assoc('ConfirmedCustomer').last[:id]
    end
    contact.customer.update!(shopify_customer_id: OTHER)
    @queries.clear
    result = Whatsapp::ShopifyContext.new(contact, graphql: method(:graphql)).call(use_confirmation: true)
    assert_equal :conflict, result[:state]
    assert_empty @queries
  end

  test 'fiscal lookup verifies a full order GID and never selects a duplicate local row' do
    id = '6100000000001'
    gid = "gid://shopify/Order/#{id}"
    local = Order.create!(shopify_order_id: gid)
    node = { 'legacyResourceId' => id }
    queries = []
    Nfe::ShopifyOrder.stub(:fetch_node, ->(query) { queries << query; node }) do
      assert_equal local, Nfe::ShopifyOrder.find(gid).local_order
      assert_raises(Nfe::ShopifyOrder::NotFound) { Nfe::ShopifyOrder.find(GID) }
      assert_raises(Nfe::ShopifyOrder::NotFound) { Nfe::ShopifyOrder.find('gid://shopify/Order/999') }
    end
    assert_equal ["id:#{id}", 'id:999'], queries
    Order.create!(shopify_order_id: id)
    assert_nil Nfe::ShopifyOrder.new(node).local_order
  end
end
