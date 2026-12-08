require 'test_helper'
require 'webmock/minitest'

class AiChatTest < ActionDispatch::IntegrationTest
  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze

  def setup
    WebMock.reset_executed_requests!
    @env = ENV['OPENAI_API_KEY']
    ENV['OPENAI_API_KEY'] = 'sk-test'
    @admin = User.create!(name: 'Admin Chat', email: 'admin_chat@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
  end

  def teardown
    @env ? ENV['OPENAI_API_KEY'] = @env : ENV.delete('OPENAI_API_KEY')
  end

  def answers(text)
    stub_request(:post, OPENAI).to_return(status: 200, body: { choices: [{ message: { content: { resposta: text }.to_json } }] }.to_json)
  end

  test 'Agentes mostra o chat; a pergunta vai com os pedidos parados e a resposta volta formatada' do
    AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Criação no Correios (site) · pedido Tiny 921075805',
                  summary: 'O SKU TAI-1435-P não existe no estoque do Correios Log.')
    3.times { |i| Attempt.create!(kinds: :send_xml, status: :error, tiny_order_id: 921_000_000 + i, order_correios_id: 25_000_000 + i,
                                  message: 'Pedido informado indisponível para faturamento ou já faturado.') }
    answers("**2 pedidos parados.**\n\n- Pedido 921075805: falta o SKU TAI-1435-P no Correios\n- 3 esperando os Correios (normal)")
    sign_in @admin

    get agents_path
    assert_response :success
    assert_select '#chat[data-controller=ai-chat] textarea[name=question]'
    assert_select '.ai-chat-chip', minimum: 3

    post ai_chat_path(format: :json), params: { question: 'Quais pedidos estão parados?' }, as: :json
    assert_response :success
    html = JSON.parse(response.body)['html']
    assert_includes html, 'Quais pedidos estão parados?'
    assert_includes html, '<strong>2 pedidos parados.</strong>'
    assert_includes html, '<li>Pedido 921075805: falta o SKU TAI-1435-P no Correios</li>'

    sent = nil
    assert_requested(:post, OPENAI) { |req| sent = JSON.parse(req.body) }
    data = sent['messages'].last['content']
    assert_includes data, '921075805'
    assert_includes data, '"esperando_os_correios_normal": 3'
    assert_equal %w[user assistant], @admin.ai_chat_messages.chronological.pluck(:role)

    get agents_path
    assert_select '.ai-chat-msg', 2 # a conversa fica salva
    delete ai_chat_path
    assert_equal 0, @admin.ai_chat_messages.count
  end

  test 'a conversa anterior vai junto e a falha da OpenAI vira resposta, sem erro na tela' do
    @admin.ai_chat_messages.create!(role: 'user', content: 'Quantos pedidos parados?')
    @admin.ai_chat_messages.create!(role: 'assistant', content: 'São 2.')
    stub_request(:post, OPENAI).to_return(status: 500, body: { error: { message: 'fora do ar' } }.to_json)
    sign_in @admin

    post ai_chat_path(format: :json), params: { question: 'E quais são?' }, as: :json

    assert_response :success
    assert_includes JSON.parse(response.body)['html'], 'Não consegui responder agora'
    assert_requested(:post, OPENAI) { |req| JSON.parse(req.body)['messages'].last['content'].include?('AGENTE: São 2.') }
  end

  test 'pergunta vazia não chama a IA e quem não é admin não usa o chat' do
    sign_in @admin
    post ai_chat_path(format: :json), params: { question: '  ' }, as: :json
    assert_response :unprocessable_entity
    assert_not_requested :post, OPENAI

    user = User.create!(name: 'Sem', email: 'sem_chat@example.com', password: 'password123')
    user.profiles << Profile.create!(name: 'Sem chat')
    sign_in user
    post ai_chat_path(format: :json), params: { question: 'Oi' }, as: :json
    assert_redirected_to root_path
    assert_equal 0, user.ai_chat_messages.count
  end
end
