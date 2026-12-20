require 'test_helper'
require 'minitest/mock'
require 'webmock/minitest'
require_relative '../../support/whatsapp_factory'
require_relative '../../support/whatsapp_shopify'

class WhatsappAgentCustomerContextTest < ActiveSupport::TestCase
  include WhatsappFactory
  include WhatsappShopify
  include ActiveJob::TestHelper
  self.fixture_table_names = []
  setup do
    setup_whatsapp
    shopify_fixtures
    @right = Customer.create!(shopify_customer_id: '42', first_name: 'Ana')
    @wrong = Customer.create!(shopify_customer_id: '84', first_name: 'Outra')
    @automation = @a.automations.create!(name: 'Teste', created_by: @agent, enabled: true, mode: 'auto')
    @cap = @automation.capability('order_lookup')
    @cap.update!(enabled: true)
    @message.update!(body: "Meu pedido #5001 é do e-mail #{EMAIL}")
  end

  def context
    Whatsapp::AgentCustomerContext.new(@conversation, @automation, graphql: method(:graphql))
  end

  def run_context_tool
    calls = 0
    ai = lambda do |body, **_options|
      calls += 1
      if calls == 1
        assert_includes body[:tools].map { |t| t[:function][:name] }, 'consultar_contexto'
        { 'tool_calls' => [{ 'id' => 'c', 'function' => { 'name' => 'consultar_contexto',
          'arguments' => { email: EMAIL, customer_id: @wrong.id, phone: '21911112222' }.to_json } }] }
      else
        @output = JSON.parse(body[:messages].last[:content])
        yield if block_given?
        { 'content' => { action: 'reply', reply: 'Resposta do modelo.' }.to_json }
      end
    end
    with_shopify do
      Whatsapp::Agent.stub(:configured?, true) do
        Ai::OpenAi.stub(:complete, ai) { Whatsapp::AgentJob.perform_now(@conversation.id, @message.id) }
      end
    end
    assert_equal 2, calls
    @conversation.reload
  end

  test 'real graph sees verified summaries, not private recovery links, coupon codes or Shopify IDs' do
    @automation.update!(mode: 'approve')
    @orders.first['customAttributes'] = [{ 'key' => 'location_name', 'value' => 'Loja Teste' },
                                         { 'key' => 'staff_name', 'value' => 'Vera' }]
    run_context_tool
    assert_equal 'BR123', @output['pedidos'].sole['rastreio'].sole['codigo']
    assert_equal 3, @output['carrinhos'].sole['quantidade']
    assert_equal 0.15, @output['cupons'].sole['percentual']
    refute_match(/recovery|PESSOAL|gid:|ana@example/, @output.to_json)
    refute_match(/customAttributes|Loja Teste|Vera/, @output.to_json)
    assert_equal 'Resposta do modelo.', @conversation.agent_draft
    assert_nil @conversation.contact.customer_id
  end

  test 'only strong evidence can repair a wrong link and never auto-send the result' do
    @conversation.contact.update!(customer: @wrong)
    assert_no_enqueued_jobs(only: Whatsapp::SendJob) { run_context_tool }
    assert_equal @right.id, @conversation.contact.customer_id
    assert_equal 'agent_link_customer', @conversation.activities.sole.action
    assert_nil @conversation.contact.confirmed_shopify_customer_id
    assert @conversation.needs_human?
    assert_nil @conversation.agent_draft
    assert_nil @output['pedidos']
  end

  test 'an agent cannot replace an attendant confirmation or use it as phone evidence' do
    @conversation.change_customer!(@wrong, user: @agent, confirm_identity: true)
    run_context_tool
    assert @conversation.needs_human?
    assert_nil @output['pedidos']
    assert_equal @wrong.id, @conversation.contact.customer_id
    assert_equal '84', @conversation.contact.confirmed_shopify_customer_id
    assert_equal 'confirm_customer', @conversation.activities.sole.action
    refute @queries.assoc('ConfirmedCustomer')
  end

  test 'ambiguous phone or email without a matching order number requires an attendant' do
    @conversation.contact.update!(customer: @wrong)
    @message.update!(body: "pedido #5002, #{EMAIL}")
    run_context_tool
    assert @conversation.needs_human?
    assert_equal @wrong.id, @conversation.contact.customer_id
    assert_equal 1, @conversation.messages.count
    @message.update!(body: "pedido #5001, #{EMAIL}")
    @orders << @orders.first.merge('id' => 'two', 'customer' => { 'id' => OTHER })
    run_context_tool
    assert_nil @output['pedidos']
    assert_match 'identidade', @conversation.agent_note
    assert_equal @wrong.id, @conversation.contact.customer_id
    assert_empty @conversation.activities
  end

  test 'agent does not overwrite a manual change made while thinking' do
    @conversation.contact.update!(customer: @wrong)
    run_context_tool { @conversation.contact.update!(customer: nil) }
    assert_nil @conversation.contact.customer_id
    assert_empty @conversation.activities
    assert @conversation.needs_human?
    assert_equal 1, @conversation.messages.count
  end

  test 'model, imported, deleted and staff text cannot establish identity, nor can another number' do
    @message.update!(historical: true)
    assert context.lookup(EMAIL, overview: true)[:erro]
    @message.update!(historical: false, deleted_at: Time.current)
    assert context.lookup(EMAIL)[:erro]
    @message.update!(deleted_at: nil, direction: 'outgoing')
    assert context.lookup(EMAIL)[:erro]
    @message.update!(direction: 'incoming')
    other = Whatsapp::Ingest.new(@b).message!(wa_message('other')).conversation
    refute context.authorized?(other)
    @cap.update!(enabled: false)
    assert context.lookup(EMAIL)[:erro]
    @cap.update!(enabled: true)
    @a.memberships.where(user: @agent).delete_all
    assert context.lookup(EMAIL)[:erro]
    assert_empty @queries
  end

  test 'disabled capability cannot be bypassed by a function call' do
    tools = Whatsapp::AgentTools.new(%w[stock_lookup], [], customer_context: context)
    assert_equal ['consultar_estoque'], tools.definitions.map { |t| t[:function][:name] }
    assert tools.call('consultar_contexto', { 'email' => EMAIL })[:erro]
    assert_empty @queries
  end

  test 'a manual request never borrows the rights of the automation creator' do
    @automation.update!(created_by: @admin)
    @profile.screen_keys = %w[whatsapp_attend]
    @profile.save!
    manual = Whatsapp::AgentCustomerContext.new(@conversation, @automation, requested_by_id: @agent.id, graphql: method(:graphql))
    assert manual.lookup(EMAIL, overview: true)[:erro]
    assert_empty @queries
  end

  test 'revocation while the model thinks prevents a private reply' do
    run_context_tool { @cap.update!(enabled: false) }
    assert @conversation.needs_human?
    assert_nil @conversation.agent_draft
    assert_equal 1, @conversation.messages.count
  end
end
