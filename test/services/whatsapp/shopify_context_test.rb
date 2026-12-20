require 'test_helper'
require 'minitest/mock'
require_relative '../../support/whatsapp_shopify'

class WhatsappShopifyContextTest < ActiveSupport::TestCase
  include WhatsappShopify
  self.fixture_table_names = []

  setup do
    shopify_fixtures
    @contact = Whatsapp::Contact.new(phone: '+5511988887777', provider_jid: '5511988887777@s.whatsapp.net')
  end

  def lookup(&block)
    Rails.stub(:cache, ActiveSupport::Cache::MemoryStore.new) do
      Whatsapp::ShopifyContext.new(@contact, graphql: block || method(:graphql)).call
    end
  end

  test 'default context used by the agent never queries PodeTrocar' do
    Whatsapp::PodeTrocar.stub(:new, -> { flunk 'Unexpected PodeTrocar lookup' }) do
      data = lookup
      assert_equal :matched, data[:state]
      refute data.key?(:exchanges)
    end
  end

  test 'the agent does not receive Martz data or initiate Martz requests' do
    Whatsapp::MartzBonuses.stub(:new, ->(*) { flunk 'Unexpected Martz lookup' }) do
      refute lookup.key?(:martz)
    end
  end

  test 'an explicitly confirmed GID without orders can still have an open cart and a personal coupon' do
    @contact.customer = Customer.new(shopify_customer_id: GID)
    @contact.confirmed_shopify_customer_id = GID
    @orders.clear
    @carts.first['shippingAddress'] = { 'phone' => '21 98888-7777' }
    context = Whatsapp::ShopifyContext.new(@contact, graphql: method(:graphql))
    data = Whatsapp::PodeTrocar.stub(:new, -> { flunk 'Unexpected lookup without orders' }) do
      context.call(use_confirmation: true, include_exchanges: true)
    end
    assert_equal :matched, data[:state]
    assert_empty data[:orders]
    assert_empty data[:exchanges][:items]
    assert_equal 3, data[:carts][:items].sole[:quantidade]
    assert_equal 'PESSOAL', data[:coupons][:items].sole[:codigo]
    assert_includes @queries.assoc('ContactCarts').last[:q], EMAIL
  end

  test 'a confirmed customer without search terms never causes a shop-wide checkout search' do
    @contact.customer = Customer.new(shopify_customer_id: '42')
    @contact.confirmed_shopify_customer_id = '42'
    @orders.clear
    @shopify_customer = { 'id' => GID }
    data = Whatsapp::ShopifyContext.new(@contact, graphql: method(:graphql)).call(use_confirmation: true)
    assert_equal :incomplete, data.dig(:carts, :state)
    refute @queries.assoc('ContactCarts')
  end

  test 'each order shows only its own unambiguous store and salesperson attributes' do
    original = @orders.first
    @orders << original.merge('id' => 'two', 'name' => '#5002', 'customAttributes' => [
      { 'key' => 'staff_name', 'value' => '  Lívia   Souza ' },
      { 'key' => 'location_name', 'value' => 'Loja Sul' },
      { 'key' => 'staff_name', 'value' => 'Lívia Souza' },
      { 'key' => 'additional_cpf_cnpj', 'value' => 'documento-privado' }
    ])
    @orders << original.merge('id' => 'three', 'name' => '#5003', 'customAttributes' => [
      { 'key' => 'location_name', 'value' => 'Loja Norte' },
      { 'key' => 'staff_name', 'value' => ' ' },
      { 'key' => 'staff_ID', 'value' => 'id-interno' }
    ])
    @orders << original.merge('id' => 'four', 'name' => '#5004', 'customAttributes' => [
      { 'key' => 'location_name', 'value' => 'Loja A' },
      { 'key' => 'location_name', 'value' => 'Loja B' },
      { 'key' => 'staff_name', 'value' => 'Bia' }
    ])

    data = lookup
    assert_match(/customAttributes\s*\{\s*key\s+value\s*\}/, Whatsapp::ShopifyContext::ORDERS)
    assert_equal 1, @queries.count { |name, _| name == 'ContactOrders' }
    assert_equal [{}, { loja: 'Loja Sul', vendedora: 'Lívia Souza' }, { loja: 'Loja Norte' }, { vendedora: 'Bia' }],
                 data.fetch(:orders).map { |o| o.slice(:loja, :vendedora) }
    refute_match(/customAttributes|documento-privado|id-interno|Loja A|Loja B/, data.to_json)
  end

  test 'checkout phone includes DDI, DDD, old mobile and trunk but not suffixes or fixed lines' do
    ['+55 (11) 98888-7777', '0055 11 98888 7777', '011988887777', '11 8888.7777', '5511988887777'].each do |phone|
      assert_includes Whatsapp::Phone.checkout_numbers(phone), '5511988887777'
    end
    %w[88887777 11988887777x 0011988887777 +5521988887777 +111988887777].each do |phone|
      refute_includes Whatsapp::Phone.checkout_numbers(phone), '5511988887777'
    end
    assert_equal %w[5511933337777], Whatsapp::Phone.checkout_numbers('11933337777')
    assert_equal %w[551133337777], Whatsapp::Phone.checkout_numbers('1133337777')
    assert_equal %w[14155550123], Whatsapp::Phone.checkout_numbers('+1 415 555 0123')
  end

  test 'groups and contacts with only a LID never query Shopify' do
    @contact.phone = nil
    @contact.provider_jid = '5511988887777@lid'
    assert_equal({ state: :no_phone }, lookup)
    @contact.phone = '+5511988887777'
    assert_equal({ state: :no_phone }, lookup)
    @contact.provider_jid = '5521988887777@s.whatsapp.net'
    assert_equal({ state: :ambiguous }, lookup)
    @contact.provider_jid = '120363401234567890@g.us'
    assert_equal({ state: :no_phone }, lookup)
    assert_empty @queries
  end

  test 'current phone is not proof and an order snapshot works even after profile change' do
    @orders.first['shippingAddress'] = { 'phone' => '21 988887777' }
    assert_equal({ state: :not_found }, lookup)
    assert_equal %w[ContactCandidates ContactOrders], @queries.map(&:first)
    @candidates.clear
    @orders.first['shippingAddress'] = nil
    @orders.first['billingAddress'] = { 'phone' => '+55 11 98888-7777' }
    data = lookup
    assert_equal :matched, data[:state]
    assert_equal 'pago', data[:orders].sole[:pagamento]
    assert_equal 'BR123', data[:orders].sole[:rastreio].sole[:codigo]
    assert_equal 'BRL', data[:orders].sole[:moeda]
    assert_equal 3, data[:carts][:items].sole[:quantidade]
    assert_equal 'PESSOAL', data[:coupons][:items].sole[:codigo]
    refute_includes data.to_json, EMAIL
    refute_includes data.to_json, GID
  end

  test 'two owners including a later page, missing customer, conflicting numbers or a stale link fail closed' do
    other = @orders.first.merge('customer' => { 'id' => OTHER }, 'id' => 'other')
    result = lookup do |doc, vars|
      next graphql(doc, vars) unless doc.include?('ContactOrders')
      { 'data' => { 'orders' => vars[:after] ? page([other]) : page(@orders, 'cursor') } }
    end
    assert_equal({ state: :ambiguous }, result)
    @contact.customer = Customer.new(shopify_customer_id: '84')
    assert_equal({ state: :conflict }, lookup)
    @orders.first['phone'] = '+5521988887777'
    assert_equal({ state: :ambiguous }, lookup)
    @orders.first['phone'] = nil
    @orders.first['customer'] = nil
    assert_equal({ state: :ambiguous }, lookup)
    @candidates << @candidates.first.merge('id' => OTHER)
    assert_equal({ state: :ambiguous }, lookup)
  end

  test 'never display carts from other shoppers, completed carts, unsafe links or conflicting addresses' do
    @carts.first['abandonedCheckoutUrl'] = 'javascript:alert(1)'
    @orders.first['fulfillments'].first['trackingInfo'].first['url'] = 'data:text/html,xxx'
    @carts << @carts.first.merge('id' => 'c2', 'customer' => { 'id' => OTHER })
    @carts << @carts.first.merge('id' => 'c3', 'completedAt' => Time.current.iso8601)
    @carts << @carts.first.merge('id' => 'c4', 'billingAddress' => { 'phone' => '21988887777' })
    data = lookup
    assert_nil data[:carts][:items].sole[:link]
    assert_nil data[:orders].sole[:rastreio].sole[:link]
    assert_match 'status:open recovery_state:not_recovered', @queries.assoc('ContactCarts').last[:q]
  end

  test 'only active, usable, individually assigned codes, with fresh verification' do
    @coupons += [discount('GENERAL', context: { '__typename' => 'DiscountCustomerAll' }),
                 discount('SEGMENT', context: { '__typename' => 'DiscountCustomerSegments' }),
                 discount('SHARED', owners: [GID, OTHER]), discount('OTHER', owners: [OTHER]),
                 discount('PAUSED', status: 'EXPIRED'), discount('ENDED', endsAt: 1.minute.ago.iso8601),
                 discount('FUTURE', startsAt: 1.minute.from_now.iso8601), discount('USED', asyncUsageCount: 1),
                 discount('ONCE', usageLimit: nil, asyncUsageCount: 1),
                 discount('MOVED'), discount('MULTIPLE', codes: { 'nodes' => [{ 'code' => 'A' }, { 'code' => 'B' }] })]
    data = lookup do |doc, vars|
      @coupons[-2] = discount('MOVED', owners: [OTHER]) if doc.include?('PersonalCouponDetails')
      graphql(doc, vars)
    end
    assert_equal 'PESSOAL', data[:coupons][:items].sole[:codigo]
    assert_equal 0.15, data[:coupons][:items].sole[:percentual]
    refute_match(/GENERAL|SEGMENT|SHARED|OTHER/, @queries.assoc('PersonalCouponDetails').last.inspect)
  end

  test 'permission to read carts without recovery URL and denied discounts do not hide orders' do
    result = lookup do |doc, vars|
      if doc.include?('PersonalCoupon') || vars[:link]
        { 'errors' => [{ 'extensions' => { 'code' => 'ACCESS_DENIED' }, 'message' => 'private error' }] }
      else
        @carts.first.delete('abandonedCheckoutUrl')
        graphql(doc, vars)
      end
    end
    assert_equal :matched, result[:state]
    assert result.dig(:carts, :link_restricted)
    assert_equal :restricted, result.dig(:coupons, :state)
    refute_includes result.to_json, 'private error'
    assert_equal({ state: :error }, lookup { raise 'private failure' })
  end

  test 'invalid search warnings and truncated orders never establish identity' do
    result = lookup { { 'extensions' => { 'search' => [{ 'warnings' => ['invalid'] }] } } }
    assert_equal({ state: :incomplete }, result)
    result = lookup do |doc, vars|
      next graphql(doc, vars) unless doc.include?('ContactOrders')
      { 'data' => { 'orders' => page(@orders, 'more') } }
    end
    assert_equal({ state: :incomplete }, result)
  end

  test 'a partial catalog has a continuation, not a false zero, and advances to the correct page' do
    fixed = discount('CREDITO', customerGets: { 'value' => { 'amount' => { 'amount' => '42.50', 'currencyCode' => 'BRL' } } })
    @coupons = [fixed]
    query = lambda do |doc, vars|
      if doc.include?('PersonalCouponIndex') && vars[:after] != '3'
        { 'data' => { 'codeDiscountNodes' => page([], (vars[:after].to_i + 1).to_s) } }
      else
        graphql(doc, vars)
      end
    end
    Rails.stub(:cache, ActiveSupport::Cache::MemoryStore.new) do
      context = Whatsapp::ShopifyContext.new(@contact, graphql: query)
      first = context.call.fetch(:coupons)
      assert_empty first[:items]
      assert_equal '3', first[:next]
      second = context.call(coupon_after: first[:next]).fetch(:coupons)
      assert_nil second[:next]
      assert_equal '42.50', second[:items].sole.dig(:valor, 'amount')
    end
  end
end
