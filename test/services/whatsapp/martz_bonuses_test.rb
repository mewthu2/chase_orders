require 'test_helper'
require 'minitest/mock'
require_relative '../../support/whatsapp_shopify'

class WhatsappMartzBonusesTest < ActiveSupport::TestCase
  include WhatsappShopify
  self.fixture_table_names = []

  class Client
    attr_accessor :orders, :customers, :bonus
    attr_reader :requests

    def initialize
      @requests = []
      @customers = []
    end

    def configured? = true

    def list(resource, **filters)
      @requests << [resource, filters]
      public_send(resource)
    end
  end

  setup do
    shopify_fixtures
    @client = Client.new
    @client.orders = [{ 'integration_name' => 'shopify', 'integration_id' => '1', 'order_number' => '5001',
                        'customer' => { 'id' => 'martz-42', 'email' => EMAIL } }]
    @bonus = { 'code' => 'mtz-one', 'customer' => { 'id' => 'martz-42', 'document' => 'sensitive' },
               'created_at' => 1.day.ago.iso8601, 'expires_at' => 2.hours.from_now.iso8601,
               'used_at' => nil, 'canceled_at' => nil, 'deleted_at' => nil }
    @client.bonus = [@bonus]
    @discount = discount('MTZ-ONE', context: { '__typename' => 'DiscountBuyerSelectionAll' },
      customerGets: { 'value' => { 'amount' => { 'amount' => '50.00', 'currencyCode' => 'BRL' } } },
      minimumRequirement: { 'greaterThanOrEqualToSubtotal' => { 'amount' => '175.00', 'currencyCode' => 'BRL' } })
    @coupons = [@discount]
    @lookup = Whatsapp::PersonalCoupons.new(method(:lookup_codes))
  end

  test 'identifies the owner through an exact order and uses Shopify amounts and the earlier expiry' do
    @client.orders.unshift('integration_id' => '101', 'order_number' => '5001', 'customer' => { 'id' => 'wrong' })
    result = lookup
    item = result[:items].sole
    assert_equal ['orders', { search: '1' }], @client.requests.assoc('orders')
    assert_equal ['bonus', { customer_id: 'martz-42', used: false, expired: false }], @client.requests.last
    assert_equal ['MTZ-ONE', 'Martz', 'Ativo', @bonus['expires_at']], item.values_at(:codigo, :origem, :status, :validade)
    assert_equal '50.00', item.dig(:valor, 'amount')
    assert_equal '175.00', item.dig(:minimo, 'amount')
    refute result[:partial]
    refute_match(/martz-42|sensitive|ana@example/, result.to_json)
    refute_includes @queries.first.first, 'MTZ-ONE'
  end

  test 'an open discount issued to this customer does not require a single-use Shopify limit' do
    [nil, 1, 3].each do |limit|
      @discount['codeDiscount']['usageLimit'] = limit
      assert_equal 'MTZ-ONE', lookup[:items].sole[:codigo]
    end
    @client.bonus = []
    assert_empty lookup[:items]
  end

  test 'the conversation panel verifies only the live cashback and keeps personal Shopify coupons' do
    @client.customers = [{ 'id' => 'martz-42', 'email' => EMAIL.upcase }]
    @client.bonus << @bonus.merge('code' => 'CANCELED', 'canceled_at' => 1.hour.ago.iso8601)
    @client.bonus << @bonus.merge('code' => 'EXPIRED', 'expires_at' => 1.minute.ago.iso8601)
    @coupons << discount('PESSOAL')
    contact = Whatsapp::Contact.new(phone: '+5511988887777', provider_jid: '5511988887777@s.whatsapp.net')
    query = lambda do |document, variables|
      next graphql(document, variables) unless document.include?('MartzCouponDetails')

      { 'data' => lookup_codes(document, variables) }
    end

    data = Rails.stub(:cache, ActiveSupport::Cache::MemoryStore.new) do
      Whatsapp::MartzClient.stub(:new, @client) do
        Whatsapp::ShopifyContext.new(contact, graphql: query).call(include_martz: true)
      end
    end

    assert_equal :matched, data[:state]
    assert_equal [['customers', { search: EMAIL }], ['orders', { customer_id: 'martz-42' }],
                  ['bonus', { customer_id: 'martz-42', used: false, expired: false }]], @client.requests
    assert_equal 'PESSOAL', data.dig(:coupons, :items).sole[:codigo]
    assert_equal ['MTZ-ONE', 'Martz', 'Ativo'], data.dig(:martz, :items).sole.values_at(:codigo, :origem, :status)
    assert_equal false, data.dig(:martz, :partial)
    assert_equal({ 'c0' => 'MTZ-ONE' }, @queries.last.last)
    refute_match(/CANCELED|EXPIRED|martz-42|sensitive/, data.to_json)
  end

  test 'email only narrows the search and never overrides a conflicting order or customer' do
    @client.customers = [{ 'id' => 'martz-42', 'email' => EMAIL }]
    @client.orders.first['customer']['id'] = 'wrong'
    assert_equal :ambiguous, lookup[:state]
    @client.orders.first['customer']['id'] = 'martz-42'
    @client.orders.first['order_number'] = 'different'
    assert_equal :ambiguous, lookup[:state]
    @client.orders.clear
    assert_equal :ambiguous, lookup[:state]
    @client.customers << { 'id' => 'other', 'email' => EMAIL }
    assert_equal :ambiguous, lookup[:state]
    refute @client.requests.assoc('bonus')
    assert_empty @queries
  end

  test 'a conflicting Shopify order ID cannot fall back to an exact email and phone' do
    @client.customers = [{ 'id' => 'martz-42', 'email' => EMAIL, 'phone' => '11988887777' }]
    @client.orders.first['integration_id'] = '999'
    assert_equal :ambiguous, lookup[:state]
    refute @client.requests.assoc('bonus')
    assert_empty @queries
  end

  test 'exact owner, code, usage and status are checked during Shopify revalidation' do
    data = @discount['codeDiscount']
    [{ 'status' => 'EXPIRED' }, { 'endsAt' => 1.minute.ago.iso8601 }, { 'startsAt' => 2.hours.from_now.iso8601 },
     { 'usageLimit' => 0 }, { 'asyncUsageCount' => 1 },
     { 'context' => { '__typename' => 'DiscountCustomerSegments' } },
     { 'context' => { '__typename' => 'DiscountCustomers', 'customers' => [{ 'id' => OTHER }] } },
     { 'codes' => { 'nodes' => [{ 'code' => 'MTZ-ONE' }, { 'code' => 'OTHER' }] } }].each do |values|
      @coupons = [@discount.merge('codeDiscount' => data.merge(values))]
      assert_empty lookup[:items]
    end
    @coupons = []
    assert lookup[:partial]
  end

  test 'no other Shopify owner or ambiguous Martz customer can supply a bonus' do
    @orders.first['customer']['id'] = OTHER
    assert_equal :ambiguous, lookup[:state]
    assert_empty @client.requests
    @orders.first['customer']['id'] = GID
    @client.orders << @client.orders.first.merge('customer' => { 'id' => 'wrong' })
    assert_equal :ambiguous, lookup[:state]
    @client.orders.pop
    @client.orders.first['integration_name'] = 'other'
    assert_equal :ambiguous, lookup[:state]
    @client.orders.first['integration_name'] = 'Shopify'
    @client.orders.first['order_number'] = '5002'
    assert_equal :ambiguous, lookup[:state]
    @client.orders.first['order_number'] = '#5001'
    @client.orders.first['customer']['email'] = 'other@example.test'
    assert_equal :ambiguous, lookup[:state]
    refute @client.requests.assoc('bonus')
    assert_empty @queries
  end

  test 'a bonus without the verified customer or with duplicate codes is never shown' do
    @client.bonus << @bonus.merge('customer' => { 'id' => 'wrong' })
    assert_equal :ambiguous, lookup[:state]
    @client.bonus = [@bonus, @bonus.merge('code' => ' MTZ-ONE ')]
    assert_empty lookup[:items]
    assert_empty @queries
  end

  test 'used, canceled, deleted, future and expired bonuses never go to Shopify' do
    @client.bonus = %w[used_at used_order_id canceled_at deleted_at expires_at].map do |field|
      @bonus.merge(field => 1.hour.ago.iso8601)
    end
    @client.bonus << @bonus.merge('created_at' => 1.hour.from_now.iso8601)
    assert_equal({ items: [], partial: false }, lookup)
    assert_empty @queries
    @client.bonus = [@bonus.except('canceled_at')]
    assert_equal :incomplete, lookup[:state]
  end

  test 'fallback requires exact unique email and the phone of the same Shopify record' do
    @client.orders = []
    candidate = { 'id' => 'martz-42', 'email' => EMAIL.upcase, 'phone' => '11988887777', 'phone_country_code' => '55' }
    @client.customers = [candidate]
    assert_equal 'MTZ-ONE', lookup[:items].sole[:codigo]
    @client.customers << candidate.merge('id' => 'different')
    assert_equal :ambiguous, lookup[:state]
    @client.customers = [candidate.merge('phone' => '21988887777')]
    assert_equal :ambiguous, lookup[:state]
    @client.customers = [candidate.merge('email' => 'other@example.test')]
    assert_equal :not_found, lookup[:state]
    assert_equal 1, @client.requests.count { |name, _| name == 'bonus' }
  end

  test 'a manually confirmed profile can be checked without orders or WhatsApp phone' do
    @orders.clear
    @shopify_customer['defaultPhoneNumber'] = { 'phoneNumber' => '+5521988887777' }
    @client.customers = [{ 'id' => 'martz-42', 'email' => EMAIL, 'phone' => '2188887777' }]
    assert_equal 1, lookup(profile: @shopify_customer)[:items].length
    refute @client.requests.assoc('orders')
    assert_equal :incomplete, lookup(profile: @shopify_customer.except('defaultPhoneNumber'))[:state]
  end

  test 'verifies multiple codes in batches and preserves the percentage on a private discount' do
    @client.bonus = (1..11).map { |i| @bonus.merge('code' => "mtz#{i}", 'created_at' => i.minutes.ago.iso8601) }
    @coupons = (1..11).map { |i| discount("MTZ#{i}") }
    items = lookup[:items]
    assert_equal 11, items.size
    assert_equal 'MTZ1', items.first[:codigo]
    assert_equal 0.15, items.first[:percentual]
    assert_equal [10, 1], @queries.map { |_, args| args.size }
  end

  private

  def lookup(profile: nil)
    Whatsapp::MartzBonuses.new(@lookup, client: @client).call(gid: GID, orders: @orders, profile: profile)
  end

  def lookup_codes(document, variables)
    @queries << [document, variables]
    variables.transform_values do |code|
      @coupons.find { |node| node.dig('codeDiscount', 'codes', 'nodes', 0, 'code') == code }
    end
  end
end
