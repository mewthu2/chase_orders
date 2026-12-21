require 'test_helper'
require 'webmock/minitest'
require 'active_support/testing/constant_stubbing'

class Ai::CustomerContactTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::ConstantStubbing
  # Cada caso cria sua conexão e pedido. As fixtures globais duplicam IDs Shopify.
  self.fixture_table_names = []

  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze
  ADDRESS = { endereco: 'Rua Sao Sebastiao', numero: '4420', complemento: '', bairro: 'Sul do Rio', cep: '88140000',
              cidade: 'Florianópolis', uf: 'SC' }.freeze

  EVO = 'https://evo.test'.freeze
  EVO_ENV = { 'WHATSAPP_EVOLUTION_URL' => EVO, 'WHATSAPP_EVOLUTION_API_KEY' => 'k', 'WHATSAPP_WEBHOOK_BASE_URL' => 'https://honey.test' }.freeze

  def setup
    [Profile::ADMIN, Profile::MANAGER, Profile::USER].each do |id|
      Profile.find_or_create_by!(id: id) { |profile| profile.name = "Perfil #{id}" }
    end
    WebMock.reset_executed_requests!
    @tracking_env = ENV['AI_TRACKING_NOTICE']
    ENV['AI_TRACKING_NOTICE'] = 'on'
    @env = ENV['OPENAI_API_KEY']
    ENV['OPENAI_API_KEY'] = 'sk-test'
    @evo_env = EVO_ENV.keys.index_with { |k| ENV[k] }
    ENV.update(EVO_ENV)
    # Segunda-feira, 10h: dentro do horário em que o agente puxa conversa.
    travel_to Time.zone.local(2026, 12, 7, 10, 0, 0)
    @support = Whatsapp::Connection.create!(name: 'Suporte CHASE', provider: 'evolution', phone: '+551151964815', state: 'connected', enabled: true)
    @fix = AiFix.create!(kind: 'endereco', status: 'sem_alteracao', subject: 'Pedido Tiny 920963834', summary: 'A IA não corrigiu o endereço.')
    stub_request(:get, 'https://viacep.com.br/ws/88140000/json/')
      .to_return(status: 200, headers: { 'Content-Type' => 'application/json' },
                 body: { cep: '88140-000', localidade: 'Santo Amaro da Imperatriz', uf: 'SC', bairro: '', ibge: '4215703' }.to_json)
  end

  def teardown
    @env ? ENV['OPENAI_API_KEY'] = @env : ENV.delete('OPENAI_API_KEY')
    @evo_env.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    @tracking_env ? ENV['AI_TRACKING_NOTICE'] = @tracking_env : ENV.delete('AI_TRACKING_NOTICE')
    travel_back
    super
  end

  # No WhatsApp o número dela está sem o nono dígito: é para esse endereço que a mensagem vai.
  def whatsapp_has(exists: true)
    stub_request(:post, %r{\A#{EVO}/chat/whatsappNumbers/})
      .to_return(status: 200, headers: { 'Content-Type' => 'application/json' },
                 body: [{ exists: exists, jid: '554899991234@s.whatsapp.net', number: '5548999991234' }].to_json)
  end

  def ask_and_send
    whatsapp_has
    contact = ask
    Ai::CustomerContact.pump!
    contact.reload
  end

  def ask(fone: '(48) 99999-1234')
    Ai::CustomerContact.ask_address!(fix: @fix, tiny_order_id: '920963834', address: ADDRESS,
                                     customer: { nome: 'MARIANA SOUZA', fone: fone }, order_number: '#5120')
  end

  def answer(content)
    stub_request(:post, OPENAI).to_return(status: 200, body: { choices: [{ message: { content: content.to_json } }] }.to_json)
  end

  # Quem recebe os avisos do agente (sem escolha nas configurações: os administradores).
  def admin!
    User.create!(name: 'Admin', email: "admin_#{SecureRandom.hex(3)}@example.com", password: 'password123')
        .tap { |u| u.profiles << Profile.find(Profile::ADMIN) }
  end

  def customer_says(contact, text)
    contact.conversation.messages.create!(connection: @support, direction: 'incoming', body: text, state: 'received', sent_at: 1.minute.from_now)
  end

  test 'não conseguiu corrigir: entra na fila e chama o cliente no WhatsApp do suporte, no número que o WhatsApp conhece' do
    contact = nil
    # O Redis mantém a chave de outros casos após o rollback do MySQL.
    stub_const(AiCustomerContactPumpJob, :SCHEDULED, "test:contact-pump:#{SecureRandom.uuid}") do
      assert_enqueued_jobs(1, only: AiCustomerContactPumpJob) { contact = ask }
    end
    assert_equal 'aguardando_numero', contact.status

    whatsapp_has
    assert_enqueued_jobs(1, only: Whatsapp::SendJob) { assert_nil Ai::CustomerContact.pump! }
    contact.reload
    assert_equal ['enviado', 1], [contact.status, contact.send_tries]
    message = contact.message
    assert_equal %w[outgoing queued], [message.direction, message.state]
    assert message.by_agent
    assert_includes message.body, 'Oi, Mariana!'
    assert_includes message.body, '#5120'
    assert_includes message.body, 'Rua Sao Sebastiao, 4420 - Sul do Rio - Florianópolis/SC - CEP 88140-000'
    assert_equal '554899991234@s.whatsapp.net', contact.conversation.contact.provider_jid
    assert contact.conversation.agent_paused, 'o agente de atendimento não responde por cima'

    assert_no_difference(-> { Whatsapp::Message.count }) { ask } # uma pergunta por pedido
  end

  test 'contra ban: uma conversa de cada vez, com intervalo, e só em horário comercial' do
    whatsapp_has
    ask
    second = Ai::CustomerContact.ask_address!(fix: @fix, tiny_order_id: '920000001', address: ADDRESS,
                                              customer: { nome: 'Ana', fone: '48999990000' }, order_number: '#5121')
    wait = Ai::CustomerContact.pump!
    assert_operator wait, :>=, Ai::CustomerContact::MIN_GAP
    assert_equal 1, Whatsapp::Message.count

    assert_operator Ai::CustomerContact.pump!, :>, 0 # ainda no intervalo
    assert_equal 'aguardando_numero', second.reload.status
    assert_match(/uma conversa de cada vez/, second.error)

    travel 7.minutes
    Ai::CustomerContact.pump!
    assert_equal 'enviado', second.reload.status

    travel_to Time.zone.local(2026, 12, 7, 20, 30)
    third = Ai::CustomerContact.ask_address!(fix: @fix, tiny_order_id: '920000002', address: ADDRESS,
                                             customer: { nome: 'Bia', fone: '48999990001' }, order_number: '#5122')
    wait = Ai::CustomerContact.pump!
    assert_operator Time.current + wait, :>=, Time.zone.local(2026, 12, 8, 9, 0) # amanhã às 9h
    assert_match(/Fora do horário/, third.reload.error)
  end

  test 'número sem WhatsApp não recebe nada e avisa a equipe' do
    admin!
    whatsapp_has(exists: false)
    contact = ask
    assert_difference(-> { AiAlert.count }, 1) { Ai::CustomerContact.pump! }
    assert_equal 'sem_telefone', contact.reload.status
    assert_equal 0, Whatsapp::Message.count
    assert_match(/não tem WhatsApp/, AiAlert.last.ai_fix.summary)
  end

  test 'WhatsApp do suporte desconectado: fica na fila, avisa a equipe uma vez e sai quando conectar' do
    admin!
    @support.update!(state: 'disconnected')
    contact = ask
    assert_difference(-> { AiAlert.count }, 1) do
      assert_operator Ai::CustomerContact.pump!, :>, 0
      travel 30.minutes
      Ai::CustomerContact.pump! # a fila tenta de novo: não repete o aviso
    end
    assert_match(/Suporte CHASE.*desconectado/, AiAlert.last.ai_fix.summary)
    assert_equal ['aguardando_numero', nil], [contact.reload.status, contact.message_id]
    assert_match(/desconectado/, contact.error)

    @support.update!(state: 'connected')
    whatsapp_has
    Ai::CustomerContact.pump!
    assert_equal 'enviado', contact.reload.status
  end

  test 'mensagem recusada pela Evolution volta para a fila uma vez' do
    contact = ask_and_send
    contact.message.update!(state: 'failed', error_code: 'provider_http_400')
    Ai::CustomerContact.sweep!
    assert_equal 'aguardando_numero', contact.reload.status

    travel 7.minutes
    Ai::CustomerContact.pump!
    assert_equal ['enviado', 2], [contact.reload.status, contact.send_tries]
    contact.message.update!(state: 'failed', error_code: 'provider_http_400')
    admin!
    assert_difference(-> { AiAlert.count }, 1) { Ai::CustomerContact.sweep! }
    assert_equal 'falhou', contact.reload.status
    assert_equal 'falhou', AiAlert.last.ai_fix.status
  end

  test 'a equipe reenviou a pergunta pela tela de conversas: o agente não manda de novo e espera a resposta' do
    contact = ask_and_send
    contact.message.update!(state: 'failed', error_code: 'provider_http_400')
    Ai::CustomerContact.sweep!
    assert_equal 'aguardando_numero', contact.reload.status

    contact.message.update!(state: 'delivered', error_code: nil) # reenviada à mão
    travel 7.minutes
    assert_no_difference(-> { Whatsapp::Message.count }) { assert_nil Ai::CustomerContact.pump! }
    assert_equal ['enviado', nil], [contact.reload.status, contact.error]
    assert_enqueued_with(job: AiCustomerReplyJob) { customer_says(contact, 'Oi, o CEP certo é 88140-000'); Ai::CustomerContact.reply_received(contact.conversation.messages.last) }
  end

  test 'pedido sem telefone não manda nada e avisa a equipe' do
    admin!
    assert_difference(-> { AiAlert.count }, 1) { assert_equal 'sem_telefone', ask(fone: '').status }
    assert_equal 0, Whatsapp::Message.count
  end

  test 'resposta do cliente com CEP: corrige o endereço, registra e agradece' do
    contact = ask_and_send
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
    contact = ask_and_send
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

  test 'acompanha o pedido corrigido até a nota emitida e avisa quando uma etapa trava' do
    AiFix.create!(kind: 'endereco', status: 'aplicada', source: 'cliente', subject: 'Pedido Tiny 920963834', summary: 'Cliente confirmou.')
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 920963834, created_at: 5.hours.ago)
    Attempt.create!(kinds: :emission_invoice, status: :error, tiny_order_id: 920963834, message: 'Nota rejeitada pelo Tiny', created_at: 3.hours.ago)

    follow = Ai::OrderFollow.new('920963834')
    assert_equal ['emission_invoice', true], [follow.current[:key], follow.stuck?]
    assert_equal 1, Ai::Radar.new.follow_cases.size

    assert_difference(-> { AiFix.where(source: 'acompanhamento', status: 'sem_alteracao').count }, 1) { Ai::CustomerContact.follow! }
    assert_includes AiFix.last.summary, 'travou na etapa "Nota emitida"'
    assert_no_difference(-> { AiFix.count }) { Ai::CustomerContact.follow! } # avisa uma vez por etapa

    Attempt.create!(kinds: :emission_invoice, status: :success, tiny_order_id: 920963834)
    assert_no_difference(-> { AiFix.where(status: 'aplicada').count }) { Ai::CustomerContact.follow! } # sem linha duplicada
    fix = AiFix.find_by(source: 'cliente', status: 'aplicada')
    assert_match(/\ANota emitida em /, fix.reload.tracking_note)
    assert_no_changes(-> { fix.reload.payload }) { Ai::CustomerContact.follow! }

    assert_empty Ai::Radar.new.follow_cases # nota emitida: concluído, sai do radar (sem esperar XML e rastreio)
  end

  test 'cliente esperando, mas a nota do pedido saiu: conversa concluída; o rastreio vai depois, quando existir' do
    contact = ask_and_send
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 920963834)
    Attempt.create!(kinds: :emission_invoice, status: :success, tiny_order_id: 920963834)

    assert_no_difference(-> { Whatsapp::Message.count }) { Ai::CustomerContact.sweep! } # ainda sem rastreio
    assert_equal ['concluido', 'nota', nil], [contact.reload.status, contact.follow_stage, contact.tracking_code]

    Attempt.create!(kinds: :send_xml, status: :success, tiny_order_id: 920963834)
    Attempt.create!(kinds: :get_tracking, status: :success, tiny_order_id: 920963834, tracking: 'AB123456789BR')
    Ai::CustomerContact.sweep!

    assert_equal 'AB123456789BR', contact.reload.tracking_code
    aviso = contact.conversation.messages.order(:id).last
    assert_includes aviso.body, 'Código de rastreio: AB123456789BR'
    assert_no_difference(-> { Whatsapp::Message.count }) { Ai::CustomerContact.sweep! } # avisa uma vez só
    assert_no_enqueued_jobs(only: AiCustomerReplyJob) { customer_says(contact, 'Oi?') ; Ai::CustomerContact.read_reply!(contact) }
  end

  test 'aviso do rastreio ao cliente fica desligado sem AI_TRACKING_NOTICE=on' do
    ENV.delete('AI_TRACKING_NOTICE')
    contact = ask_and_send
    %i[create_correios_order emission_invoice send_xml].each { |k| Attempt.create!(kinds: k, status: :success, tiny_order_id: 920963834) }
    Attempt.create!(kinds: :get_tracking, status: :success, tiny_order_id: 920963834, tracking: 'AB123456789BR')
    assert_no_difference(-> { Whatsapp::Message.count }) { Ai::CustomerContact.sweep! }
    assert_equal 'concluido', contact.reload.status
  end

  test 'pedido já criado no Correios enquanto esperava na fila: não pergunta ao cliente' do
    whatsapp_has
    contact = ask
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 920963834)

    assert_nil Ai::CustomerContact.pump!
    assert_equal 'concluido', contact.reload.status
    assert_equal 0, Whatsapp::Message.count
  end

  test 'aviso do rastreio espera o horário comercial e avisa a equipe se o número do suporte cair' do
    contact = ask_and_send
    %i[create_correios_order emission_invoice send_xml].each { |k| Attempt.create!(kinds: k, status: :success, tiny_order_id: 920963834) }
    Attempt.create!(kinds: :get_tracking, status: :success, tiny_order_id: 920963834, tracking: 'AB123456789BR')
    travel_to Time.zone.local(2026, 12, 7, 21, 0, 0)
    assert_no_difference(-> { Whatsapp::Message.count }) { Ai::CustomerContact.sweep! }
    assert_equal 'concluido', contact.reload.status

    @support.update!(state: 'disconnected')
    admin!
    travel_to Time.zone.local(2026, 12, 8, 10, 0, 0)
    assert_difference(-> { AiAlert.count }, 1) { Ai::CustomerContact.sweep! }

    @support.update!(state: 'connected')
    assert_difference(-> { Whatsapp::Message.count }, 1) { Ai::CustomerContact.sweep! }
  end
end

