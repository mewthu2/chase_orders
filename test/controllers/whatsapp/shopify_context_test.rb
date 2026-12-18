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
    with_shopify do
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
    with_shopify { get @route }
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
end
