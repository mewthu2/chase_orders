require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'

class AiChatTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze

  def setup
    WebMock.reset_executed_requests!
    @env = ENV['OPENAI_API_KEY']
    ENV['OPENAI_API_KEY'] = 'sk-test'
    # Estes testes conferem a conversa no formato do chat/completions (modelo antigo); o /v1/responses dos GPT-5/6
    # com ferramentas tem os testes dele (test/services/ai/open_ai_test.rb).
    %w[completude estoque].each { |key| AiAgentConfig.for(key).update!(model: 'gpt-4.1') }
    @admin = User.create!(name: 'Admin Chat', email: 'admin_chat@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
  end

  def teardown
    @env ? ENV['OPENAI_API_KEY'] = @env : ENV.delete('OPENAI_API_KEY')
  end

  def reply(content: nil, tool_calls: nil)
    { status: 200, body: { choices: [{ message: { role: 'assistant', content:, tool_calls: }.compact }] }.to_json }
  end

  def ask(question, agent: 'completude')
    post ai_chat_path(agent:, format: :json), params: { question: }, as: :json
    assert_response :success
    data = JSON.parse(response.body)
    perform_enqueued_jobs
    get data['poll']
    JSON.parse(response.body)
  end

  test 'Agentes mostra o chat no card; a pergunta vai com os pedidos parados e a resposta volta formatada' do
    AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Criação no Correios (site) · pedido Tiny 921075805',
                  summary: 'O SKU TAI-1435-P não existe no estoque do Correios Log.')
    3.times { |i| Attempt.create!(kinds: :send_xml, status: :error, tiny_order_id: 921_000_000 + i, order_correios_id: 25_000_000 + i,
                                  message: 'Pedido informado indisponível para faturamento ou já faturado.') }
    # Erro gravado com o número do Tiny e o sucesso depois com o do Correios: o pedido já passou, não vai no resumo.
    2.times { Attempt.create!(kinds: :create_correios_order, status: :error, tiny_order_id: 921_052_206, message: 'bairro não presente') }
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 921_052_206, order_correios_id: 25_700_001)
    stub_request(:post, OPENAI).to_return(reply(content: "**2 pedidos parados.**\n\n- Pedido 921075805: falta o SKU TAI-1435-P no Correios\n- 3 esperando os Correios (normal)"))
    sign_in @admin

    get agents_path
    assert_response :success
    assert_select '.ai-agent-card #chat-completude[data-controller=ai-chat] textarea[name=question]' # o chat fica no card do agente
    assert_select '.ai-chat-chip', minimum: 3

    data = ask('Quais pedidos estão parados?')
    assert data['done']
    assert_includes data['html'], '<strong>2 pedidos parados.</strong>'
    assert_includes data['html'], '<li>Pedido 921075805: falta o SKU TAI-1435-P no Correios</li>'

    sent = nil
    assert_requested(:post, OPENAI) { |req| sent = JSON.parse(req.body) }
    context = sent['messages'].map { |m| m['content'] }.join("\n")
    assert_includes context, '921075805'
    assert_includes context, 'Tiny 921000002 (Correios 25000002)' # os números dos pedidos vão junto
    assert_not_includes context, '921052206'
    assert_equal 'consultar_pedido_site', sent['tools'].first.dig('function', 'name')
    assert_equal %w[user assistant], @admin.ai_chat_messages.chronological.pluck(:role)

    get agents_path
    assert_select '.ai-chat-msg', 2 # a conversa fica salva
    delete ai_chat_path(agent: 'completude')
    assert_equal 0, @admin.ai_chat_messages.count
  end

  test 'com superpoderes a IA recebe as ações e executa o que a pessoa pede; sem, só consulta' do
    stub_request(:post, OPENAI).to_return(reply(content: 'Só consulto.'))
    sign_in @admin
    ask('Grave o NCM 61046200 no TAI-1435')
    sent = nil
    assert_requested(:post, OPENAI) { |req| sent = JSON.parse(req.body) }
    assert_not_includes sent['tools'].map { |t| t.dig('function', 'name') }, 'gravar_ncm'
    assert_includes sent['messages'].first['content'], 'Você não altera nada pelo chat'

    WebMock.reset!
    @admin.update!(ai_super_powers: true)
    Product.create!(sku: 'TAI-1435-P')
    call = { id: 'call_1', type: 'function', function: { name: 'gravar_ncm', arguments: { sku_ou_modelo: 'TAI-1435', ncm: '61046200' }.to_json } }
    stub_request(:post, OPENAI).to_return(reply(tool_calls: [call]), reply(content: 'Pronto: NCM 61046200 gravado no TAI-1435-P.'))
    get agents_path
    assert_select '.ai-chat-powers'
    AiAgentConfig.for('completude').update!(require_approval: true) # padrão é executar direto
    data = ask('Grave o NCM 61046200 no TAI-1435')

    # A ação altera dados: a tarefa pausa e o chat mostra "Aprovar / Recusar".
    run = AiRun.last
    assert_equal ['aguardando_aprovacao', 'gravar_ncm'], [run.status, run.pending[:tool]]
    assert_not data['done']
    assert data['waiting']
    assert_includes data['progress'], 'Posso fazer isto?'
    assert_nil Product.find_by(sku: 'TAI-1435-P').ncm

    post approve_ai_run_path(run, format: :json)
    assert_response :success
    perform_enqueued_jobs
    get ai_chat_path(agent: 'completude', after: run.subject_id, format: :json)
    data = JSON.parse(response.body)

    assert_includes data['html'], 'NCM 61046200 gravado'
    assert_equal '61046200', Product.find_by(sku: 'TAI-1435-P').ncm
    assert_equal [@admin.id, 'gravar_ncm', true], AiChatAction.last.then { |a| [a.user_id, a.tool, a.ok] }
    assert_equal 'concluida', run.reload.status
    assert_equal [true, @admin.name], run.data[:approvals].first.values_at('aprovada', 'por')

    # Sem pedir aprovação (o padrão; Agentes › Configuração), executa direto.
    WebMock.reset!
    AiAgentConfig.for('completude').update!(require_approval: false)
    stub_request(:post, OPENAI).to_return(reply(tool_calls: [call]), reply(content: 'Feito de novo.'))
    data = ask('Grave de novo')
    assert_includes data['html'], 'Feito de novo.'
  end

  test 'a IA consulta o pedido nas ferramentas (Honey, Tiny, Shopify) antes de responder' do
    Attempt.create!(kinds: :emission_invoice, status: :error, tiny_order_id: 921_083_189, message: 'O campo "Bairro" não foi preenchido')
    call = { id: 'call_1', type: 'function', function: { name: 'consultar_pedido_site', arguments: { referencia: '921083189' }.to_json } }
    stub_request(:post, OPENAI).to_return(reply(tool_calls: [call]), reply(content: 'O pedido 921083189 é da Juliane, bairro vazio na nota.'))
    tiny = { pedido: { numero: '76349', numero_ecommerce: '5120', situacao: 'Aprovado', id_nota_fiscal: '',
                       cliente: { nome: 'Juliane', bairro: '', cep: '39.705-000' }, itens: [{ item: { codigo: 'LEG128', descricao: 'Legging', quantidade: '1' } }] } }
    sign_in @admin

    data = Tiny::Orders.stub(:obtain_order, ->(*) { tiny }) do
      Ai::ChatTools.stub_any_shopify(nil) { ask('O que houve com o 921083189?') }
    end

    assert_includes data['html'], 'O pedido 921083189 é da Juliane'
    second = nil
    assert_requested(:post, OPENAI, times: 2)
    WebMock::RequestRegistry.instance.requested_signatures.hash.keys.each { |sig| second = JSON.parse(sig.body) if sig.body.include?('"tool_call_id"') }
    tool_result = JSON.parse(second['messages'].find { |m| m['role'] == 'tool' }['content'])
    assert_equal 921_083_189, tool_result['id_tiny']
    assert_equal 'Juliane', tool_result.dig('tiny', 'cliente', 'nome')
    assert_equal 'emission_invoice', tool_result.dig('honey', 'tentativas', 0, 'etapa')
  end

  test 'a conversa anterior vai junto e a falha da OpenAI vira resposta, sem erro na tela' do
    @admin.ai_chat_messages.create!(role: 'user', content: 'Quantos pedidos parados?')
    @admin.ai_chat_messages.create!(role: 'assistant', content: 'São 2.')
    stub_request(:post, OPENAI).to_return(status: 500, body: { error: { message: 'fora do ar' } }.to_json)
    sign_in @admin

    data = ask('E quais são?')

    assert_includes data['html'], 'Não consegui responder agora'
    assert_requested(:post, OPENAI) { |req| JSON.parse(req.body)['messages'].any? { |m| m['role'] == 'assistant' && m['content'] == 'São 2.' } }
  end

  test 'quem tem a permissão do agente (Ver) usa o chat e vê o agente em Geral › Agentes; sem ela, não' do
    stub_request(:post, OPENAI).to_return(reply(content: 'Tudo certo.'))
    profile = Profile.create!(name: 'Operação')
    ScreenPermission.create!(profile:, screen_key: 'agent_completude', actions: 'V')
    user = User.create!(name: 'Op', email: 'op_chat@example.com', password: 'password123')
    user.profiles << profile
    sign_in user

    get agents_path
    assert_response :success
    assert_select '.ai-agent-card', 1
    assert ask('Oi')['done']
    assert_equal %w[completude completude], user.ai_chat_messages.pluck(:agent)

    get ai_radar_path
    assert_response :success
    post run_ai_fixes_path
    assert_redirected_to root_path # Executar não liberado
  end

  test 'cada pessoa tem a sua conversa: um usuário não vê, não recebe e não apaga a conversa do outro' do
    stub_request(:post, OPENAI).to_return(reply(content: 'Resposta só do admin.'))
    sign_in @admin
    ask('Pergunta secreta do admin')

    profile = Profile.create!(name: 'Operação 2')
    ScreenPermission.create!(profile:, screen_key: 'agent_completude', actions: 'VEX')
    other = User.create!(name: 'Outra', email: 'outra_chat@example.com', password: 'password123')
    other.profiles << profile
    sign_in other

    get agents_path
    assert_response :success
    assert_select '.ai-chat-msg', 0
    assert_not_includes response.body, 'Pergunta secreta do admin'
    assert_not_includes response.body, 'Resposta só do admin.'

    get ai_chat_path(agent: 'completude', after: 0, format: :json) # não recebe as respostas do outro
    assert_not JSON.parse(response.body)['done']

    delete ai_chat_path(agent: 'completude') # "Nova conversa" só apaga a própria
    assert_equal 2, @admin.ai_chat_messages.count
  end

  test 'pergunta vazia não chama a IA e quem não tem o agente não usa o chat' do
    sign_in @admin
    post ai_chat_path(agent: 'completude', format: :json), params: { question: '  ' }, as: :json
    assert_response :unprocessable_entity
    assert_no_enqueued_jobs only: AiChatJob

    user = User.create!(name: 'Sem', email: 'sem_chat@example.com', password: 'password123')
    user.profiles << Profile.create!(name: 'Sem chat')
    sign_in user
    post ai_chat_path(agent: 'completude', format: :json), params: { question: 'Oi' }, as: :json
    assert_response :forbidden
    assert_equal 0, user.ai_chat_messages.count
    get agents_path
    assert_redirected_to root_path
  end

  test 'Agente de Estoque: só admins veem; responde com as ferramentas de estoque e anexa a planilha pedida' do
    Product.create!(sku: 'LEG-1-P', shopify_product_name: 'Legging Um')
    StockReservation.create!(account: :b2b, tiny_order_id: 'H10', sku: 'LEG-1-P', quantity: 3, source: 'sale')
    %w[CORREIOS_ESTOQUE CORREIOS_CARTAO_POSTAGEM_2 TOKEN_LOG_PRODUCTION2].each { |k| ENV[k] ||= k == 'CORREIOS_ESTOQUE' ? 'https://apps.correios.com.br/efulfillment/v1/produtos/' : 'x' }
    stub_request(:get, %r{/produtos/LEG-1-P/estoque}).to_return(status: 200, body: { total: 10, reservado: 0, disponivel: 10 }.to_json)
    stock = { id: 'c1', type: 'function', function: { name: 'estoque_correios', arguments: { conta: 'b2b', skus: [], filtro: '', so_com_saldo: true }.to_json } }
    file = { id: 'c2', type: 'function', function: { name: 'gerar_arquivo', arguments: { formato: 'xlsx', titulo: 'Estoque Log02', conjunto: 'ds1', colunas: [], linhas: [], observacao: '' }.to_json } }
    stub_request(:post, OPENAI).to_return(reply(tool_calls: [stock]), reply(tool_calls: [file]), reply(content: 'Disponível real no Log02: **7 peças**. A planilha está anexada.'))
    sign_in @admin

    get agents_path
    assert_select '#chat-estoque[data-ai-chat-key-value=estoque] .ai-chat-min', 1 # dá para minimizar
    assert_select '#chat-completude .ai-chat-min', 1
    assert_select '#chat-estoque .ai-chat-chip', minimum: 3
    data = ask('Estoque do Correios 02 descontando os pedidos não criados, em planilha', agent: 'estoque')

    assert_includes data['html'], '<strong>7 peças</strong>'
    assert_select Nokogiri::HTML(data['html']), 'a.ai-chat-file.is-xlsx[download]', 1
    answer = @admin.ai_chat_messages.where(agent: 'estoque').last
    assert_equal 1, answer.files.count
    assert_match(/\.xlsx\z/, answer.files.first.filename.to_s)
    first = nil
    assert_requested(:post, OPENAI, times: 3)
    WebMock::RequestRegistry.instance.requested_signatures.hash.keys.each { |sig| first ||= JSON.parse(sig.body) if sig.uri.to_s.include?('openai') }
    assert_includes first['tools'].map { |t| t.dig('function', 'name') }, 'consultar_banco'
    assert_includes first['messages'].first['content'], 'Agente Especialista do Honey'

    delete ai_chat_path(agent: 'estoque') # nova conversa apaga também os arquivos
    assert_equal 0, ActiveStorage::Attachment.where(record_type: 'AiChatMessage').count

    profile = Profile.create!(name: 'Operação estoque')
    ScreenPermission.create!(profile:, screen_key: 'agent_completude', actions: 'VEX')
    user = User.create!(name: 'Op Estoque', email: 'op_estoque@example.com', password: 'password123')
    user.profiles << profile
    sign_in user
    get agents_path
    assert_select '#chat-estoque', 0
    post ai_chat_path(agent: 'estoque', format: :json), params: { question: 'Oi' }, as: :json
    assert_response :forbidden
  end
end

# Nos testes, a Shopify não é chamada: devolve o pedido dado.
class Ai::ChatTools
  def self.stub_any_shopify(node)
    original = instance_method(:shopify_order)
    define_method(:shopify_order) { |_query| node }
    yield
  ensure
    define_method(:shopify_order, original)
  end
end
