require 'test_helper'
require 'minitest/mock'
require 'webmock/minitest'
require_relative '../../support/whatsapp_factory'
require_relative '../../support/whatsapp_shopify'

class WhatsappShopifyContextAccessTest < ActionDispatch::IntegrationTest
  include WhatsappFactory
  include WhatsappShopify
  self.fixture_table_names = []

  setup do
    setup_whatsapp
    sign_in @agent
    shopify_fixtures
    @right = Customer.create!(shopify_customer_id: '42', first_name: 'Ana', email: EMAIL)
    @wrong = Customer.create!(shopify_customer_id: '84', first_name: 'Outra')
    @route = shopify_context_whatsapp_conversation_path(@conversation, format: :json)
    @link = link_customer_whatsapp_conversation_path(@conversation)
  end

  test 'panel uses server-side contact, not caller parameters, and polling stays local' do
    with_exchange_lookup(->(**_) { { items: [], history: [] } }) do
      get whatsapp_conversations_path
      assert_response :success
      assert_select '#wa-shopify'
      get whatsapp_conversation_path(@conversation), as: :json
      assert response.parsed_body['can_view_shopify']
      assert_empty @queries
      get @route, params: { phone: '21911112222', customer_id: @wrong.id }
    end
    assert_response :success
    assert_match 'no-store', response.headers['Cache-Control']
    assert_equal 'matched', response.parsed_body['state']
    assert_equal '#5001', response.parsed_body['orders'].sole['numero']
    refute_includes @queries.to_s, '21911112222'
    assert_nil @conversation.contact.reload.customer_id
  end

  test 'membership, groups and customer and order screens limit the endpoint' do
    other = Whatsapp::Ingest.new(@b).message!(wa_message('other')).conversation
    group = @a.contacts.create!(provider_jid: '120363401234567890@g.us')
    with_shopify do
      get shopify_context_whatsapp_conversation_path(other), as: :json
      assert_response :not_found
      get shopify_context_whatsapp_conversation_path(@a.conversations.create!(contact: group)), as: :json
      assert_response :not_found
      [%w[whatsapp_attend customers], %w[whatsapp_attend orders], %w[customers orders]].each do |keys|
        @profile.screen_keys = keys
        @profile.save!
        get @route
        assert_response :forbidden
      end
    end
    assert_empty @queries
  end

  test 'explicit replacement invalidates old draft, conflicts and stale writes never reveal data' do
    @conversation.contact.update!(customer: @wrong)
    @conversation.update!(agent_draft: 'Mensagem sobre cadastro anterior')
    version = @conversation.contact.cache_key_with_version
    get whatsapp_conversation_path(@conversation), as: :json
    refute_includes response.body, 'Outra'
    assert_nil response.parsed_body['orders_url']
    with_shopify { get @route }
    assert_equal 'conflict', response.parsed_body['state']
    refute_includes response.body, '5001'
    get customers_whatsapp_conversation_path(@conversation), params: { q: EMAIL }, as: :json
    assert_equal '42', response.parsed_body['customers'].sole['shopify_id']
    patch @link, params: { customer_id: @right.id }, as: :json
    assert_response :conflict
    patch @link, params: { customer_id: @right.id, expected_customer_id: @wrong.id, contact_version: version }, as: :json
    assert_response :success
    assert_nil @conversation.reload.agent_draft
    assert_equal @right, @conversation.contact.customer
    assert_equal 'link_customer', @conversation.activities.sole.action
    with_exchange_lookup(->(**_) { { items: [], history: [] } }) { get @route }
    assert_equal 'matched', response.parsed_body['state']
    assert_equal 'Ana', response.parsed_body.dig('customer', 'name')
    assert_equal orders_path(customer_id: @right.id), response.parsed_body['orders_url']
    patch @link, params: { customer_id: nil, expected_customer_id: @wrong.id, contact_version: version }, as: :json
    assert_response :conflict
    assert_equal @right.id, @conversation.contact.reload.customer_id
    patch @link, params: { customer_id: nil, expected_customer_id: @right.id }, as: :json
    assert_response :success
    assert_nil @conversation.contact.reload.customer_id
  end

  test 'an operator cannot see another number or change its customer by posting an ID' do
    other = Whatsapp::Ingest.new(@b).message!(wa_message('unreachable')).conversation
    patch link_customer_whatsapp_conversation_path(other), params: { customer_id: @right.id }, as: :json
    assert_response :not_found
    assert_nil other.contact.reload.customer_id
    @profile.screen_keys = %w[whatsapp_attend orders]
    @profile.save!
    patch @link, params: { customer_id: @right.id }, as: :json
    assert_response :forbidden
    assert_nil @conversation.contact.reload.customer_id
  end

  test 'reconfirming the current link loads only its Shopify orders, carts, coupons and exchanges' do
    contact = @conversation.contact
    contact.update!(customer: @right)
    @orders.first['shippingAddress'] = { 'phone' => '21 98888-7777' }
    @carts.first['billingAddress'] = { 'phone' => '21 98888-7777' }
    with_shopify { get @route, params: { identity_confirmed: true, customer_id: @right.id } }
    assert_equal 'not_found', response.parsed_body['state']
    assert_nil contact.reload.confirmed_shopify_customer_id
    @queries.clear
    @orders << @orders.first.merge('id' => 'gid://shopify/Order/2', 'name' => '#5002', 'shippingAddress' => nil)
    @orders << @orders.first.merge('id' => 'gid://shopify/Order/3', 'name' => '#5003', 'customer' => { 'id' => OTHER },
                                   'shippingAddress' => { 'phone' => contact.phone })
    @carts << @carts.first.merge('id' => 'other', 'customer' => { 'id' => OTHER })
    @coupons << discount('OUTRA', owners: [OTHER])
    version = contact.cache_key_with_version
    @conversation.update!(agent_draft: 'Antes da confirmação')
    patch @link, params: confirmation, as: :json
    assert_response :success
    assert_not_equal version, response.parsed_body['contact_version']
    assert_equal '42', contact.reload.confirmed_shopify_customer_id
    assert_nil @conversation.reload.agent_draft
    activity = @conversation.activities.sole
    assert_equal ['confirm_customer', @agent.id], [activity.action, activity.user_id]
    calls = []
    lookup = lambda do |**args|
      calls << args
      { items: [{ protocol: 'PT-1' }], history: [] }
    end
    with_exchange_lookup(lookup) { get @route }
    assert_response :success
    data = response.parsed_body
    assert_equal 'matched', data['state']
    assert data['identity_confirmed']
    assert_equal %w[#5001 #5002], data['orders'].pluck('numero')
    assert_equal 'BR123', data['orders'].first['rastreio'].sole['codigo']
    assert_equal 3, data.dig('carts', 'items').sole['quantidade']
    assert_equal 'PESSOAL', data.dig('coupons', 'items').sole['codigo']
    assert_equal 'PT-1', data.dig('exchanges', 'items').sole['protocol']
    assert_equal GID, calls.sole[:confirmed_customer_id]
    assert_equal %w[#5001 #5002], calls.sole[:orders].pluck('name')
    assert_equal GID, @queries.assoc('ConfirmedCustomer').last[:id]
    assert_equal 'customer_id:42', @queries.assoc('ContactOrders').last[:q]
    assert_includes @queries.assoc('ContactCarts').last[:q], EMAIL
    refute @queries.assoc('ContactCandidates')
    refute_includes @queries.to_s, '11988887777'
    refute_match(/5003|OUTRA|ana@example/, response.body)
  end

  test 'manual confirmation checks access, version, expected owner and group' do
    patch @link, params: confirmation.except(:contact_version), as: :json
    assert_response :conflict
    patch @link, params: confirmation.merge(expected_shopify_id: '84'), as: :json
    assert_response :conflict
    group = @a.contacts.create!(provider_jid: '120363401234567890@g.us')
    patch link_customer_whatsapp_conversation_path(@a.conversations.create!(contact: group)), params: confirmation, as: :json
    assert_response :unprocessable_entity
    @profile.screen_keys = %w[whatsapp_attend customers]
    @profile.save!
    patch @link, params: confirmation, as: :json
    assert_response :forbidden
    assert_nil @conversation.contact.reload.customer_id
    assert_empty @conversation.activities
  end

  test 'a stale or missing Shopify account never falls back to a different phone owner' do
    patch @link, params: confirmation, as: :json
    assert_response :success
    with_exchange_lookup(->(**_) { flunk 'unexpected exchange request' }) do
      [nil, { 'id' => OTHER }].each do |profile|
        @shopify_customer = profile
        get @route
        assert_equal 'conflict', response.parsed_body['state']
        refute response.parsed_body.key?('orders')
      end
      @right.update!(shopify_customer_id: '99')
      get @route
      assert_equal 'conflict', response.parsed_body['state']
    end
    assert_equal %w[ConfirmedCustomer ConfirmedCustomer], @queries.map(&:first)
  end

  test 'unlink, phone changes and replacement invalidate manual identity confirmation' do
    contact = @conversation.contact
    patch @link, params: confirmation, as: :json
    assert_equal '42', contact.reload.confirmed_shopify_customer_id
    patch @link, params: { expected_customer_id: @right.id, customer_id: nil }, as: :json
    assert_response :success
    assert_nil contact.reload.confirmed_shopify_customer_id
    patch @link, params: confirmation, as: :json
    assert_equal '42', contact.reload.confirmed_shopify_customer_id
    contact.update!(phone: '+551188887777', provider_jid: '551188887777@s.whatsapp.net')
    assert_equal '42', contact.reload.confirmed_shopify_customer_id
    contact.update!(phone: '+5521988887777')
    assert_nil contact.reload.confirmed_shopify_customer_id
    patch @link, params: confirmation, as: :json
    assert_equal '42', contact.reload.confirmed_shopify_customer_id
    contact.update!(customer: @wrong)
    assert_nil contact.reload.confirmed_shopify_customer_id
  end

  test 'a read-only attendant cannot grant or remove a confirmation' do
    @profile.update!(screen_actions: { 'whatsapp_attend' => 'V', 'customers' => 'V', 'orders' => 'V' })
    get whatsapp_conversation_path(@conversation), as: :json
    assert response.parsed_body['can_view_shopify']
    refute response.parsed_body['can_link_customer']
    patch @link, params: confirmation, as: :json
    assert_response :forbidden
    assert_nil @conversation.contact.reload.confirmed_shopify_customer_id
    assert_empty @conversation.activities
  end

  test 'a stale contact changing its provider number clears a concurrent confirmation' do
    previous = Whatsapp::Contact.find(@conversation.contact_id)
    patch @link, params: confirmation, as: :json
    assert_response :success
    previous.update!(provider_jid: '5521988887777@s.whatsapp.net')
    assert_nil previous.reload.confirmed_shopify_customer_id
  end

  test 'changing the Shopify mapping during exchange lookup discards all results' do
    patch @link, params: confirmation, as: :json
    lookup = lambda do |**_|
      @right.update!(shopify_customer_id: '99')
      { items: [{ protocol: 'private' }] }
    end
    with_exchange_lookup(lookup) { get @route }
    assert_response :conflict
    assert_empty response.body
  end

  test 'CPF search is explicit, private, permission checked and never links automatically' do
    path = customers_whatsapp_conversation_path(@conversation)
    Order.create!(customer: @right, note_attributes: [{ 'name' => 'additional_cpf_cnpj', 'value' => '52998224725' }])
    post path, params: { cpf: '529.982.247-25' }, as: :json
    assert_response :success
    assert_match 'no-store', response.headers['Cache-Control']
    assert_equal @right.id, response.parsed_body['customers'].sole['id']
    refute_match(/52998224725|529\.982\.247-25/, response.body)
    assert_nil @conversation.contact.reload.customer_id
    post path, params: { cpf: '52998224726', customer_query: EMAIL }, as: :json
    assert_response :unprocessable_entity
    post path, params: { customer_query: EMAIL }, as: :json
    assert_equal @right.id, response.parsed_body['customers'].sole['id']
    other = Whatsapp::Ingest.new(@b).message!(wa_message('other')).conversation
    post customers_whatsapp_conversation_path(other), params: { cpf: '52998224725' }, as: :json
    assert_response :not_found
    @profile.screen_keys = %w[whatsapp_attend customers]
    @profile.save!
    post path, params: { cpf: '52998224725' }, as: :json
    assert_response :forbidden
  end

  test 'an in-flight result is discarded when the contact changes' do
    lookup = Object.new
    contact = @conversation.contact
    other = @wrong
    lookup.define_singleton_method(:call) do |**_|
      contact.update!(customer: other)
      { state: :matched, orders: ['private'] }
    end
    Whatsapp::ShopifyContext.stub(:new, ->(_contact) { lookup }) { get @route }
    assert_response :conflict
    assert_empty response.body
  end

  test 'PodeTrocar receives only verified orders and the phone of the conversation' do
    verified = @orders.first
    @orders << verified.merge('id' => 'gid://shopify/Order/2', 'name' => '#5002', 'email' => 'other@example.test',
                              'customAttributes' => [{ 'key' => 'staff_name', 'value' => 'Outra vendedora' }],
                              'shippingAddress' => { 'phone' => '21911112222' })
    verified['customAttributes'] = [{ 'key' => 'location_name', 'value' => 'Loja Teste' },
                                    { 'key' => 'staff_name', 'value' => 'Vera' }]
    calls = []
    exchanges = { items: [{ protocol: 'EX-1' }], history: [{ protocol: 'EX-2' }] }
    lookup = lambda do |orders:, phone:|
      calls << { orders: orders, phone: phone }
      exchanges
    end
    with_exchange_lookup(lookup) do
      get @route, params: { customer_id: @wrong.id, phone: '21911112222', email: 'other@example.test',
                            order_id: '2', order_number: '5002' }
    end
    assert_response :success
    assert_equal({ orders: [verified.except('customAttributes')], phone: @conversation.contact.phone }, calls.sole)
    assert_equal ['Loja Teste', 'Vera'], response.parsed_body['orders'].sole.values_at('loja', 'vendedora')
    refute_includes response.body, 'Outra vendedora'
    assert_equal exchanges.as_json, response.parsed_body['exchanges']
    refute_includes response.body, '#5002'
    refute_includes response.body, EMAIL
  end

  test 'a conflicting link or ambiguous identity prevents a PodeTrocar lookup' do
    with_exchange_lookup(->(**_) { flunk 'Unexpected PodeTrocar lookup' }) do
      @conversation.contact.update!(customer: @wrong)
      get @route
      assert_response :success
      assert_equal 'conflict', response.parsed_body['state']
      refute response.parsed_body.key?('exchanges')

      @conversation.contact.update!(customer: nil)
      @candidates << @candidates.first.merge('id' => OTHER)
      get @route
      assert_response :success
      assert_equal 'ambiguous', response.parsed_body['state']
      refute response.parsed_body.key?('exchanges')
    end
  end

  test 'groups and unauthorized conversations never query PodeTrocar' do
    group = @a.contacts.create!(provider_jid: '120363401234567890@g.us')
    other = Whatsapp::Ingest.new(@b).message!(wa_message('other')).conversation
    with_exchange_lookup(->(**_) { flunk 'Unexpected PodeTrocar lookup' }) do
      get shopify_context_whatsapp_conversation_path(@a.conversations.create!(contact: group)), as: :json
      assert_response :not_found
      get shopify_context_whatsapp_conversation_path(other), as: :json
      assert_response :not_found
      [%w[whatsapp_attend customers], %w[whatsapp_attend orders], %w[customers orders]].each do |keys|
        @profile.screen_keys = keys
        @profile.save!
        get @route
        assert_response :forbidden
      end
    end
  end

  test 'revoking attendance during a PodeTrocar lookup discards the entire response' do
    lookup = lambda do |**_|
      @profile.screen_keys = %w[customers orders]
      @profile.save!
      { items: [{ protocol: 'EX-1' }], history: [] }
    end
    with_exchange_lookup(lookup) { get @route }
    assert_includes [403, 404], response.status
    assert_empty response.body
  end

  test 'an unavailable PodeTrocar section preserves the verified Shopify results' do
    with_exchange_lookup(->(**_) { { state: :error } }) { get @route }
    assert_response :success
    data = response.parsed_body
    assert_equal 'matched', data['state']
    assert_equal({ 'state' => 'error' }, data['exchanges'])
    assert_equal '#5001', data['orders'].sole['numero']
    assert_equal 3, data.dig('carts', 'items').sole['quantidade']
    assert_equal 'PESSOAL', data.dig('coupons', 'items').sole['codigo']
  end

  test 'only verified orders reach Martz and a failed lookup preserves personal coupons' do
    @orders << @orders.first.merge('id' => 'gid://shopify/Order/2', 'name' => '#5002',
                                   'customer' => { 'id' => OTHER }, 'shippingAddress' => { 'phone' => '21988887777' })
    calls = []
    lookup = lambda do |**args|
      calls << args
      { state: :restricted }
    end
    Whatsapp::MartzBonuses.stub(:new, ->(_coupons) { lookup }) do
      with_exchange_lookup(->(**_) { { items: [] } }) do
        get @route, params: { martz_id: 'ignored', email: 'wrong@example.test', customer_id: @wrong.id }
        assert_response :success
        assert_equal 'restricted', response.parsed_body.dig('martz', 'state')
        assert_equal 'PESSOAL', response.parsed_body.dig('coupons', 'items').sole['codigo']
        assert_equal GID, calls.sole[:gid]
        assert_equal ['#5001'], calls.sole[:orders].pluck('name')
        get @route, params: { coupon_after: 'more' }
        refute response.parsed_body.key?('martz')
        @conversation.contact.update!(customer: @wrong)
        get @route
        assert_equal 'conflict', response.parsed_body['state']
        refute response.parsed_body.key?('martz')
        assert_equal 1, calls.length
      end
    end
  end

  test 'coupon pages can only be combined while the resolved Shopify owner is the same' do
    Whatsapp::MartzBonuses.stub(:new, ->(_) { ->(**_) { { items: [] } } }) do
      with_exchange_lookup(->(**_) { { items: [] } }) do
        get @route
        key = response.parsed_body.fetch('coupon_owner')
        assert_predicate key, :present?
        refute_includes key, GID
        get @route, params: { coupon_after: 'more' }
        assert_equal key, response.parsed_body.fetch('coupon_owner')
        @candidates.first['id'] = OTHER
        @orders.first['customer']['id'] = OTHER
        get @route, params: { coupon_after: 'more' }
        refute_equal key, response.parsed_body.fetch('coupon_owner')
      end
    end
  end

  test 'changing the selected customer while reading Martz discards the entire response' do
    lookup = lambda do |**_|
      @conversation.contact.update!(customer: @wrong)
      { items: [{ codigo: 'PRIVATE' }] }
    end
    Whatsapp::MartzBonuses.stub(:new, ->(_coupons) { lookup }) do
      with_exchange_lookup(->(**_) { { items: [] } }) { get @route }
    end
    assert_response :conflict
    assert_empty response.body
  end

  private

  def confirmation
    contact = @conversation.contact.reload
    { customer_id: @right.id, expected_customer_id: contact.customer_id, identity_confirmed: true,
      expected_shopify_id: @right.shopify_customer_id, contact_version: contact.cache_key_with_version }
  end

  def with_exchange_lookup(lookup, &request)
    Whatsapp::PodeTrocar.stub(:new, -> { lookup }) { with_shopify(&request) }
  end
end
