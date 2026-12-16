require 'test_helper'
require 'webmock/minitest'
require_relative '../support/whatsapp_factory'

# Tarefas em passos dos agentes de chat (Ai::Graphs::ChatGraph), a tela de Tarefas e a configuração única.
class AiTasksTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze

  def setup
    @env = ENV['OPENAI_API_KEY']
    ENV['OPENAI_API_KEY'] = 'sk-test'
    # Estes testes conferem a conversa no formato do chat/completions (modelo antigo); o /v1/responses dos GPT-5/6
    # com ferramentas tem os testes dele (test/services/ai/open_ai_test.rb).
    %w[completude estoque].each { |key| AiAgentConfig.for(key).update!(model: 'gpt-4.1') }
    @admin = User.create!(name: 'Admin Tarefas', email: 'admin_tarefas@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
  end

  def teardown
    @env ? ENV['OPENAI_API_KEY'] = @env : ENV.delete('OPENAI_API_KEY')
  end

  def reply(content: nil, tool_calls: nil)
    { status: 200, body: { choices: [{ message: { role: 'assistant', content:, tool_calls: }.compact }] }.to_json }
  end

  def json_reply(data) = reply(content: data.to_json)

  def call(name, args, id = SecureRandom.hex(3)) = { id:, type: 'function', function: { name:, arguments: args.to_json } }

  test 'pedido complexo vira plano: executa cada passo, revisa, acrescenta o que faltou e responde com tudo' do
    Product.create!(sku: 'LEG-1-P', shopify_product_name: 'Legging Um')
    plan = call('planejar_tarefa', { objetivo: 'Relatório de reservas', passos: ['Levantar as reservas do Log02', 'Conferir os produtos'] })
    sql = call('consultar_banco', { sql: 'SELECT COUNT(*) AS n FROM products', motivo: 'contar' })
    stub_request(:post, OPENAI).to_return(
      reply(tool_calls: [plan]),                                   # agir: planeja
      reply(content: 'Nenhuma reserva no Log02.'),                 # passo 1
      reply(tool_calls: [sql]), reply(content: '1 produto.'),      # passo 2 (consulta e responde)
      json_reply(completo: false, motivo: 'Falta o total por SKU.', passos_extras: ['Somar por SKU']), # revisar
      reply(content: 'Total por SKU: zero.'),                      # passo extra
      json_reply(completo: true, motivo: 'Ok', passos_extras: []), # revisar de novo
      reply(content: '**Relatório pronto**: sem reservas, 1 produto.') # resposta final
    )
    sign_in @admin

    post ai_chat_path(agent: 'estoque', format: :json), params: { question: 'Monte um relatório de reservas e produtos' }, as: :json
    question_id = JSON.parse(response.body)['after']
    perform_enqueued_jobs

    run = AiRun.last
    assert_equal ['concluida', 'Ai::Graphs::ChatGraph', 3, 3], [run.status, run.graph, run.plan.size, run.plan_done]
    assert_equal %w[agir passo passo revisar passo revisar responder], run.steps.map(&:node)
    assert_equal ['Nenhuma reserva no Log02.', '1 produto.', 'Total por SKU: zero.'], run.data[:notes].map { |n| n['resultado'] }

    get ai_chat_path(agent: 'estoque', after: question_id, format: :json)
    assert_includes JSON.parse(response.body)['html'], '<strong>Relatório pronto</strong>'

    composed = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.any? do |r|
      r.body.to_s.include?('RESULTADOS DOS PASSOS DA TAREFA') && r.body.to_s.include?('Total por SKU: zero.')
    end
    assert composed, 'a resposta final usa os resultados dos passos'

    get ai_run_path(run)
    assert_response :success
    assert_match 'Somar por SKU', response.body
    get ai_runs_path(agent: 'estoque')
    assert_select "a[href='#{ai_run_path(run)}']"
  end

  test 'configuração única: só admin; salva modelo, limites e o liga/desliga de cada agente' do
    user = User.create!(name: 'Sem', email: 'sem_cfg@example.com', password: 'password123')
    sign_in user
    get ai_settings_path
    assert_redirected_to root_path

    sign_in @admin
    get ai_settings_path
    assert_response :success
    assert_select 'select[name="agents[whatsapp][model]"]'
    assert_select 'input[name="agents[estoque][max_steps]"]'

    patch ai_settings_path, params: { agents: { estoque: { enabled: '0', model: 'gpt-4o', max_steps: '5', max_tool_rounds: '6' },
                                                completude: { enabled: '0', require_approval: '0' } },
                                      alert_user_ids: [@admin.id] }
    assert_redirected_to ai_settings_path
    assert_equal [false, 'gpt-4o', 5, 6], AiAgentConfig.for('estoque').then { |c| [c.enabled, c.model, c.max_steps, c.max_tool_rounds] }
    assert_not AiAgentSetting.current.enabled
    assert_not AiAgentConfig.for('completude').require_approval
    assert_equal [@admin.id], AiAgentSetting.current.alert_user_ids

    post ai_chat_path(agent: 'estoque', format: :json), params: { question: 'Oi' }, as: :json
    assert_response :unprocessable_entity # desligado

    patch ai_settings_path, params: { agents: { estoque: { max_steps: '0' } } }
    assert_match(/Especialista/, flash[:alert])
  end

  test 'agente do WhatsApp: cada mensagem vira uma tarefa com as consultas e a decisão; desligado, não age' do
    extend WhatsappFactory
    setup_whatsapp
    automation = @a.automations.create!(name: 'Auto', enabled: true, mode: 'approve', instructions: 'Oi')
    stub_request(:post, OPENAI).to_return(reply(content: { action: 'reply', reply: 'Olá!', question: '', reason: 'saudação' }.to_json))

    decision = Whatsapp::Agent.new(automation).decide([{ from: 'cliente', text: 'Oi', at: Time.current }], subject: @conversation)
    assert_equal 'reply', decision.action
    run = AiRun.last
    assert_equal ['whatsapp', 'concluida', @conversation, 'Olá!'], [run.agent, run.status, run.subject, run.output]
    assert_equal %w[pensar decidir], run.steps.map(&:node)
    assert_equal 'reply', run.data.dig(:decision, :action)
    assert_nil run.data[:convo] # a conversa com a IA não fica no banco

    AiAgentConfig.for('whatsapp').update!(enabled: false)
    assert_no_enqueued_jobs(only: Whatsapp::AgentJob) { Whatsapp::AgentJob.schedule(@conversation, @message) }
  end

  test 'tarefa do WhatsApp mostra a conversa com o cliente, a sugestão para validar e o campo para responder' do
    extend WhatsappFactory
    setup_whatsapp
    @conversation.update!(agent_draft: 'Seu pedido sai amanhã!', agent_draft_for_id: @message.id)
    run = AiRun.create!(agent: 'whatsapp', graph: 'Ai::Graphs::WhatsappGraph', status: 'concluida', subject: @conversation, input: 'Olá')

    sign_in @agent
    get ai_run_path(run)
    if response.redirect? # atendente sem acesso ao agente: o admin vê
      sign_in @admin
      get ai_run_path(run)
    end
    assert_response :success
    assert_select '#ai-run-wa .ai-wa-msg', text: /Olá/
    assert_select '[data-wa-send-draft="Seu pedido sai amanhã!"]'
    assert_select '#ai-run-wa form[data-wa-compose] textarea'
    assert_select "#ai-run-wa[data-send-url='#{whatsapp_conversation_messages_path(@conversation, format: :json)}']"

    other = AiRun.create!(agent: 'whatsapp', graph: 'Ai::Graphs::WhatsappGraph', status: 'concluida', subject: @a.automations.create!(name: 'T', enabled: false, mode: 'approve'), input: 'x')
    get ai_run_path(other)
    assert_select '#ai-run-wa', count: 0
  end
end
