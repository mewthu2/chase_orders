require 'test_helper'
require_relative '../../support/whatsapp_factory'
class WhatsappAutomationsTest < ActionDispatch::IntegrationTest
  include WhatsappFactory
  include ActiveJob::TestHelper
  self.fixture_table_names = []
  setup { setup_whatsapp }

  test 'attendants cannot manage automations' do
    sign_in @agent
    get whatsapp_automations_path
    assert_response :forbidden
    patch auto_close_whatsapp_automations_path, params: { enabled: 'false' }
    assert_response :forbidden
    assert_empty Whatsapp::Setting.all
  end

  test 'one global switch persists across visits without changing the agent or creating a setting on read' do
    sign_in @admin
    agent = @a.automations.create!(name: 'Vendas', enabled: true)
    get whatsapp_automations_path
    assert_response :success
    assert_select 'button[role=switch][aria-checked=true]:not([disabled])', count: 1
    assert_select 'form[action=?] input[name=enabled][value=false]', auto_close_whatsapp_automations_path
    assert_empty Whatsapp::Setting.all

    2.times do
      patch auto_close_whatsapp_automations_path, params: { enabled: 'false' }
      assert_redirected_to whatsapp_automations_path
    end
    refute Whatsapp::Setting.sole.auto_close_enabled?
    follow_redirect!
    assert_select 'button[role=switch][aria-checked=false]', text: /Desativado/
    assert_select 'form[action=?] input[name=enabled][value=true]', auto_close_whatsapp_automations_path
    assert agent.reload.enabled?

    patch auto_close_whatsapp_automations_path, params: { enabled: 'true' }
    assert_redirected_to whatsapp_automations_path
    follow_redirect!
    assert_select 'button[role=switch][aria-checked=true]', text: /Ativado/
    assert Whatsapp::Setting.sole.auto_close_enabled?
    assert agent.reload.enabled?
  end

  test 'malformed submissions never enable the switch' do
    sign_in @admin
    Whatsapp::Setting.set_auto_close!(false)
    [nil, 'wrong', ['true']].each do |enabled|
      patch auto_close_whatsapp_automations_path, params: { enabled: enabled }
      assert_response :unprocessable_entity
      refute Whatsapp::Setting.auto_close_enabled?
    end
  end

  test 'server pause is visible and cannot be bypassed or change the stored preference' do
    previous = ENV['WHATSAPP_AUTO_CLOSE_ENABLED']
    sign_in @admin
    Whatsapp::Setting.set_auto_close!(true)
    ENV['WHATSAPP_AUTO_CLOSE_ENABLED'] = 'false'
    get whatsapp_automations_path
    assert_select 'button[role=switch][aria-checked=false][disabled]'
    patch auto_close_whatsapp_automations_path, params: { enabled: 'false' }
    assert_redirected_to whatsapp_automations_path
    assert Whatsapp::Setting.sole.auto_close_enabled?
    refute Whatsapp::Setting.auto_close_enabled?
  ensure
    ENV['WHATSAPP_AUTO_CLOSE_ENABLED'] = previous
  end

  test 'admin creates an automation from what was learned, edits and teaches a gap' do
    sign_in @admin
    get whatsapp_automations_path
    assert_response :success
    post whatsapp_automations_path, params: { connection_id: @a.id, name: 'Resposta automática', template: '1' }
    automation = @a.automations.sole
    assert_redirected_to whatsapp_automation_path(automation)
    assert_equal 'approve', automation.mode
    refute automation.enabled?
    assert_equal Whatsapp::LearnedTemplate::RULES.size, automation.rules.count
    get whatsapp_automation_path(automation)
    assert_response :success

    patch whatsapp_automation_path(automation), params: { automation: { enabled: 'true', mode: 'auto' } }
    assert automation.reload.enabled?
    assert automation.auto?

    gap = automation.gaps.create!(conversation: @conversation, message_id: @message.id, question: 'Tem desconto na primeira compra?')
    post teach_gap_whatsapp_automation_path(automation, gap_id: gap.id), params: { rule: { trigger: gap.question, response: 'Sim, cupom BEMVINDA10.' } }
    assert_equal 'taught', gap.reload.state
    assert_equal 'Sim, cupom BEMVINDA10.', gap.rule.response
  end

  test 'approved draft keeps the agent on; a message written by the team pauses it' do
    automation = @a.automations.create!(name: 'Auto', enabled: true)
    @conversation.update!(agent_draft: 'Oi!', agent_draft_for_id: @message.id, agent_draft_finish: true)
    sign_in @agent
    post whatsapp_conversation_messages_path(@conversation), params: { client_nonce: SecureRandom.uuid, body: 'Oi!', from_draft: '1' }
    assert_response :accepted
    @conversation.reload
    refute @conversation.agent_paused?
    assert_nil @conversation.agent_draft
    assert_equal 'closed', @conversation.state

    patch whatsapp_conversation_path(@conversation), params: { operation: 'reopen' }
    post whatsapp_conversation_messages_path(@conversation), params: { client_nonce: SecureRandom.uuid, body: 'Escrevi eu' }
    assert @conversation.reload.agent_paused?
    assert_equal 'responding', @conversation.stage
    get whatsapp_conversation_path(@conversation, format: :json)
    assert_equal automation.name, response.parsed_body.dig('automation', 'name')
    assert_equal 'Respondendo', response.parsed_body['stage_label']
  end

  test 'conversation mode turns itself off after the configured minutes without the team writing' do
    automation = @a.automations.create!(name: 'Auto', enabled: true, conversation_mode_minutes: 20)
    sign_in @admin
    patch whatsapp_automation_path(automation), params: { automation: { conversation_mode_minutes: '15' } }
    assert_equal 15, automation.reload.conversation_mode_minutes

    sign_in @agent
    post whatsapp_conversation_messages_path(@conversation), params: { client_nonce: SecureRandom.uuid, body: 'Escrevi eu' }
    assert @conversation.reload.agent_paused?
    get whatsapp_conversation_path(@conversation, format: :json)
    assert_in_delta 15.minutes.from_now, Time.zone.parse(response.parsed_body['agent_paused_until']), 5

    # Ainda dentro do prazo: a cliente escreve e o agente segue fora.
    message = @conversation.messages.create!(connection: @a, direction: 'incoming', state: 'received', body: 'Oi?', sent_at: Time.current)
    Whatsapp::AgentJob.schedule(@conversation, message)
    assert @conversation.reload.agent_paused?
    assert_no_enqueued_jobs(only: Whatsapp::AgentJob) { Whatsapp::AgentJob.schedule(@conversation, message) }

    travel 16.minutes do
      message = @conversation.messages.create!(connection: @a, direction: 'incoming', state: 'received', body: 'Alguém?', sent_at: Time.current)
      assert_enqueued_with(job: Whatsapp::AgentJob) { Whatsapp::AgentJob.schedule(@conversation, message) }
      refute @conversation.reload.agent_paused?
    end

    automation.update!(conversation_mode_minutes: 0)
    @conversation.update!(agent_paused: true)
    assert_nil @conversation.agent_paused_until
    travel(2.days) { refute @conversation.expire_agent_pause! }
  end

  test 'capabilities start off and the admin turns one on and edits its question class' do
    automation = @a.automations.create!(name: 'Auto', enabled: true)
    sign_in @admin
    get whatsapp_automation_path(automation)
    assert_response :success
    assert_includes response.body, 'Disponibilidade nas lojas'
    assert_includes response.body, 'Pedido da cliente'
    assert_empty automation.capabilities

    patch capability_whatsapp_automation_path(automation, key: 'stock_lookup'), params: { capability: { enabled: 'true' } }
    assert_redirected_to whatsapp_automation_path(automation, anchor: 'funcionalidades')
    patch capability_whatsapp_automation_path(automation, key: 'stock_lookup'), params: { capability: { trigger: 'perguntar onde tem' } }
    cap = automation.capabilities.sole
    assert cap.enabled?
    assert_equal 'perguntar onde tem', cap.trigger_text
    patch capability_whatsapp_automation_path(automation, key: 'inventada'), params: { capability: { enabled: 'true' } }
    assert_response :not_found
  end

  test 'when the conversation mode time runs out the agent comes back and suggests for the unanswered customer message' do
    @a.automations.create!(name: 'Auto', enabled: true)
    assert_equal 10, @a.automations.sole.conversation_mode_minutes
    sign_in @agent
    assert_enqueued_with(job: Whatsapp::ResumeAgentJob) do
      post whatsapp_conversation_messages_path(@conversation), params: { client_nonce: SecureRandom.uuid, body: 'Já te respondo' }
    end
    message = @conversation.messages.create!(connection: @a, direction: 'incoming', state: 'received', body: 'E aí?', sent_at: Time.current)

    Whatsapp::ResumeAgentJob.perform_now(@conversation.id) # cedo demais: segue no modo conversa
    assert @conversation.reload.agent_paused?

    travel 11.minutes do
      assert_enqueued_with(job: Whatsapp::AgentJob, args: [@conversation.id, message.id]) { Whatsapp::ResumeAgentJob.perform_now(@conversation.id) }
      @conversation.reload
      refute @conversation.agent_paused?
      assert_equal Whatsapp::AgentJob::THINKING, @conversation.agent_note
    end
  end

  test 'stage filters list pending and needs-human conversations' do
    sign_in @agent
    get whatsapp_conversations_path(format: :json), params: { state: 'pending' }
    assert_equal [@conversation.id], response.parsed_body['conversations'].map { |c| c['id'] }
    get whatsapp_conversations_path(format: :json), params: { state: 'responding' }
    assert_empty response.parsed_body['conversations']
    get whatsapp_conversations_path(format: :json), params: { human: '1' }
    assert_empty response.parsed_body['conversations']
  end
end
