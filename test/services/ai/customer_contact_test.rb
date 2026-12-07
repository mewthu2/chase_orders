require 'test_helper'
require 'webmock/minitest'

class Ai::CustomerContactTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze
  ADDRESS = { endereco: 'Rua Sao Sebastiao', numero: '4420', complemento: '', bairro: 'Sul do Rio', cep: '88140000',
              cidade: 'Florianópolis', uf: 'SC' }.freeze

  def setup
    WebMock.reset_executed_requests!
    @env = ENV['OPENAI_API_KEY']
    ENV['OPENAI_API_KEY'] = 'sk-test'
    @support = Whatsapp::Connection.create!(name: 'Suporte CHASE', provider: 'evolution', phone: '+551151964815', state: 'connected', enabled: true)
    @fix = AiFix.create!(kind: 'endereco', status: 'sem_alteracao', subject: 'Pedido Tiny 920963834', summary: 'A IA não corrigiu o endereço.')
    stub_request(:get, 'https://viacep.com.br/ws/88140000/json/')
      .to_return(status: 200, headers: { 'Content-Type' => 'application/json' },
                 body: { cep: '88140-000', localidade: 'Santo Amaro da Imperatriz', uf: 'SC', bairro: '', ibge: '4215703' }.to_json)
  end

  def teardown
    @env ? ENV['OPENAI_API_KEY'] = @env : ENV.delete('OPENAI_API_KEY')
  end

  def ask(fone: '(48) 99999-1234')
    Ai::CustomerContact.ask_address!(fix: @fix, tiny_order_id: '920963834', address: ADDRESS,
                                     customer: { nome: 'MARIANA SOUZA', fone: fone }, order_number: '#5120')
  end

  def answer(content)
    stub_request(:post, OPENAI).to_return(status: 200, body: { choices: [{ message: { content: content.to_json } }] }.to_json)
  end

  def customer_says(contact, text)
    contact.conversation.messages.create!(connection: @support, direction: 'incoming', body: text, state: 'received', sent_at: 1.minute.from_now)
  end

  test 'não conseguiu corrigir: chama o cliente no WhatsApp do suporte pedindo para confirmar o endereço' do
    contact = nil
    assert_enqueued_jobs(1, only: Whatsapp::SendJob) { contact = ask }

    assert_equal 'enviado', contact.status
    message = contact.message
    assert_equal %w[outgoing queued], [message.direction, message.state]
    assert message.by_agent
    assert_includes message.body, 'Oi, Mariana!'
    assert_includes message.body, '#5120'
    assert_includes message.body, 'Rua Sao Sebastiao, 4420 - Sul do Rio - Florianópolis/SC - CEP 88140-000'
    assert_equal '+5548999991234', contact.conversation.contact.phone
    assert contact.conversation.agent_paused, 'o agente de atendimento não responde por cima'

    assert_no_difference(-> { Whatsapp::Message.count }) { ask } # uma pergunta por pedido
  end

  test 'WhatsApp do suporte desconectado: fica na fila e sai quando conectar' do
    @support.update!(state: 'disconnected')
    contact = ask
    assert_equal ['aguardando_numero', nil], [contact.status, contact.message_id]

    @support.update!(state: 'connected')
    Ai::CustomerContact.sweep!
    assert_equal 'enviado', contact.reload.status
  end

  test 'pedido sem telefone não manda nada' do
    assert_equal 'sem_telefone', ask(fone: '').status
    assert_equal 0, Whatsapp::Message.count
  end

  test 'resposta do cliente com CEP: corrige o endereço, registra e agradece' do
    contact = ask
    assert_enqueued_with(job: AiCustomerReplyJob) { customer_says(contact, 'Oi! O certo é Santo Amaro da Imperatriz, CEP 88140-000, Rua São Sebastião 4420') }
    answer(action: 'corrigir', cep: '88140-000', endereco: 'Rua São Sebastião', numero: '4420', complemento: '', bairro: '',
           cidade: 'Santo Amaro da Imperatriz', uf: 'SC', confidence: 0.95, reason: 'Cliente informou o CEP.')

    Ai::CustomerContact.read_reply!(contact)

    correction = AddressCorrection.for('920963834')
    assert_equal ['88140000', 'Santo Amaro da Imperatriz', 'SC', 'Rua São Sebastião'], [correction.cep, correction.cidade, correction.uf, correction.endereco]
    assert_equal 'resolvido', contact.reload.status
    fix = AiFix.last
    assert_equal %w[aplicada cliente], [fix.status, fix.source]
    assert_includes contact.conversation.messages.order(:id).last.body, 'Obrigado, Mariana!'
  end

  test 'resposta sem CEP fica para o suporte e avisa a equipe' do
    admin = User.create!(name: 'Admin', email: 'admin_wa@example.com', password: 'password123')
    admin.profiles << Profile.find(Profile::ADMIN)
    contact = ask
    customer_says(contact, 'Oi, quem é?')
    answer(action: 'sem_dados', cep: '', endereco: '', numero: '', complemento: '', bairro: '', cidade: '', uf: '', confidence: 0.9, reason: 'O cliente não mandou o endereço.')

    assert_difference(-> { AiAlert.count }, 1) { Ai::CustomerContact.read_reply!(contact) }

    assert_equal 'respondeu', contact.reload.status
    assert_equal %w[sem_alteracao cliente], [AiFix.last.status, AiFix.last.source]
    assert_nil AddressCorrection.for('920963834')
    assert_no_difference(-> { WebMock::RequestRegistry.instance.times_executed(WebMock::RequestPattern.new(:post, OPENAI)) }) do
      Ai::CustomerContact.read_reply!(contact) # mesma resposta não é lida de novo
    end
  end
end
