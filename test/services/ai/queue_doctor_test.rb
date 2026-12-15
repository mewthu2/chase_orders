require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'

class Ai::QueueDoctorTest < ActiveSupport::TestCase
  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze
  ADDRESS = { endereco: 'Rua das Flores', numero: '10', complemento: '', bairro: '', cep: '35500000', cidade: 'Divinópolis', uf: 'MG' }.freeze

  def setup
    WebMock.reset_executed_requests!
    begin
      keys = $redis.keys('ai_queue_check:*') + $redis.keys('ai_queue_wait:*') + [Ai::QueueDoctor::RADAR_KEY]
      $redis.del(*keys)
    rescue StandardError
      nil
    end
    AiRule.import_docs!
    @env = ENV.to_h.slice('OPENAI_API_KEY', 'TOKEN_TINY3_PRODUCTION')
    ENV['OPENAI_API_KEY'] = 'sk-test'
    ENV['TOKEN_TINY3_PRODUCTION'] = 'tiny3'
    travel_to Time.zone.local(2026, 12, 7, 10, 0, 0)
    stub_request(:get, 'https://viacep.com.br/ws/35500000/json/')
      .to_return(status: 200, headers: { 'Content-Type' => 'application/json' },
                 body: { cep: '35500-000', logradouro: '', bairro: '', localidade: 'Divinópolis', uf: 'MG', ibge: '3122306' }.to_json)
    stub_request(:get, %r{viacep\.com\.br/ws/MG/}).to_return(status: 200, headers: { 'Content-Type' => 'application/json' }, body: '[]')
  end

  def teardown
    %w[OPENAI_API_KEY TOKEN_TINY3_PRODUCTION].each { |k| @env[k] ? ENV[k] = @env[k] : ENV.delete(k) }
    travel_back
  end

  def admin!
    User.create!(name: 'Admin', email: "admin_#{SecureRandom.hex(3)}@example.com", password: 'password123')
        .tap { |u| u.profiles << Profile.find(Profile::ADMIN) }
  end

  # Erro repetido na fila, há uma hora.
  def failing(kind, text, tries: 4, tiny_order_id: 921_043_578, order_correios_id: '25514036', field: :message)
    tries.times do |i|
      Attempt.create!(kinds: kind, status: :error, tiny_order_id:, order_correios_id:, field => text, created_at: (60 - i).minutes.ago)
    end
  end

  # Redis em memória (o dos testes não roda): para os casos que dependem do que a rotina guardou.
  class FakeRedis
    def initialize = @data = {}
    def get(key) = @data[key]
    def set(key, value, **) = (@data[key] = value.to_s) && 'OK'
    def exists?(key) = @data.key?(key)
    def del(*keys) = keys.flatten.count { |k| @data.delete(k) }
    def keys(pattern) = @data.keys.select { |k| File.fnmatch(pattern, k) }
  end

  def with_fake_redis
    real = $redis
    $redis = FakeRedis.new
    yield
  ensure
    $redis = real
  end

  def openai_answers(answer)
    stub_request(:post, OPENAI).to_return(status: 200, body: { choices: [{ message: { content: answer.to_json } }] }.to_json)
  end

  def run_with_tiny(address = ADDRESS, &block)
    Tiny::Orders.stub(:obtain_order, ->(*) { { pedido: { endereco_entrega: address } } }, &block)
  end

  test 'XML indisponível para faturamento é espera dos Correios: não atua nem avisa' do
    # Como vem dos Correios: acento escapado e espaços não quebráveis (U+00A0).
    failing(:send_xml, "Pedido informado (25514403) indispon\\u00edvel\u00A0para\u00A0faturamento ou j\\u00e1 faturado.")
    failing(:send_xml, 'Pedido informado (25514404) indisponível para faturamento ou já faturado.', order_correios_id: '25514404', tiny_order_id: 921_000_001)

    assert_empty Ai::QueueDoctor.new.stuck
    assert_no_difference(-> { AiFix.count }) { Ai::QueueDoctor.run_pending }
  end

  test 'pedido que já passou na fila (sucesso com outra chave) não está travado' do
    failing(:create_correios_order, 'Erro qualquer do Correios', order_correios_id: nil)
    assert_equal 1, Ai::QueueDoctor.new.stuck.size

    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 921_043_578, order_correios_id: '25514418',
                    created_at: 5.minutes.ago)
    assert_empty Ai::QueueDoctor.new.stuck
  end

  test 'erro intercalado com a espera dos Correios também é espera' do
    failing(:send_xml, 'Pedido informado (25514038) indisponível para faturamento ou já faturado.', tries: 3)
    Attempt.create!(kinds: :send_xml, status: :error, tiny_order_id: 921_043_578, order_correios_id: '25514036',
                    error: 'Nenhuma tag prod encontrada na nota 921083541', created_at: 10.minutes.ago)
    assert_empty Ai::QueueDoctor.new.stuck
  end

  test 'erro recente ou de poucas tentativas ainda é da rotina' do
    failing(:send_xml, 'Erro 500 dos Correios', tries: 2)
    assert_empty Ai::QueueDoctor.new.stuck
  end

  test 'pedido que já passou na fila não é caso' do
    failing(:send_xml, 'Erro 500 dos Correios')
    Attempt.create!(kinds: :send_xml, status: :success, order_correios_id: '25514036', tiny_order_id: 921_043_578)
    assert_empty Ai::QueueDoctor.new.stuck
  end

  test 'bairro não presente na criação: completa pelo CEP e registra como corrigido' do
    failing(:create_correios_order, 'bairro não presente', order_correios_id: nil, field: :error)

    run_with_tiny { Ai::QueueDoctor.run_pending }

    assert_equal 'Centro', AddressCorrection.for(921_043_578).bairro
    fix = AiFix.last
    assert_equal %w[fila aplicada], [fix.kind, fix.status]
    assert_includes fix.summary, 'bairro "Centro"'
    assert_no_difference(-> { AiFix.count }) { run_with_tiny { Ai::QueueDoctor.run_pending } } # não repete o caso
  end

  test 'nota recusada por bairro: grava o certo e avisa a equipe com o que digitar no Tiny' do
    admin!
    failing(:emission_invoice, 'A nota fiscal não foi enviada, pois contêm erros O campo "Bairro" não foi preenchido ou está inválido')

    assert_difference(-> { AiAlert.count }, 1) { run_with_tiny { Ai::QueueDoctor.run_pending } }

    fix = AiFix.last
    assert_equal %w[fila sem_alteracao], [fix.kind, fix.status]
    assert_includes fix.summary, 'o certo é bairro "Centro"'
    assert_includes fix.summary, 'Já corrigi no Tiny'
    assert_equal 'Centro', AddressCorrection.for(921_043_578).bairro
  end

  test 'nota recusada por bairro do cliente vazio: usa o bairro do endereço de entrega do mesmo pedido' do
    failing(:emission_invoice, 'A nota fiscal não foi enviada, pois contêm erros O campo "Bairro" não foi preenchido ou está inválido')
    client = { endereco: 'Rua Dois', numero: '26', complemento: 'Casa, Residencial imperial', bairro: '', cep: '39.705-000',
               cidade: 'São João Evangelista', uf: 'MG' }
    delivery = client.merge(bairro: 'Residencial imperial')

    Tiny::Orders.stub(:obtain_order, ->(*) { { pedido: { cliente: client, endereco_entrega: delivery } } }) { Ai::QueueDoctor.run_pending }

    fix = AiFix.last
    assert_equal %w[fila sem_alteracao], [fix.kind, fix.status]
    assert_includes fix.summary, 'o certo é bairro "Residencial imperial" (bairro pelo endereço de entrega)'
    assert_equal 'Residencial imperial', AddressCorrection.for(921_043_578).bairro
    assert_not_requested :get, %r{viacep} # já resolveu pelo endereço de entrega
  end

  test 'caso aberto cujo pedido passou na fila depois (nota corrigida no Tiny) vira Resolvido depois' do
    fix = AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Emissão da nota (site) · pedido Tiny 921083189', summary: 'Digite o bairro no Tiny.',
                        payload: { fila: 'emission_invoice', erro: 'Bairro' }, created_at: 2.hours.ago)
    other = AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Emissão da nota (site) · pedido Tiny 921000002', summary: 'x',
                          payload: { fila: 'emission_invoice' }, created_at: 2.hours.ago)
    Attempt.create!(kinds: :emission_invoice, status: :success, tiny_order_id: 921_083_189)

    Ai::QueueDoctor.run_pending

    assert_equal %w[superado sem_alteracao], [fix.reload.status, other.reload.status]
  end

  test 'erro que a IA não resolve vira caso para alguém, com o histórico do erro no pedido à IA' do
    admin!
    failing(:create_correios_order_honey, 'Correios 500: detached entity passed to persist', tiny_order_id: nil, order_correios_id: nil)
    Attempt.where(kinds: :create_correios_order_honey).update_all(b2b_order_id: 166)
    openai_answers(diagnosis: 'Erro interno dos Correios repetido: confira se o pedido 166 já existe lá.', confidence: 0.8, action: 'nenhuma', campo: '', valor: '')

    assert_difference(-> { AiAlert.count }, 1) { Ai::QueueDoctor.run_pending }

    fix = AiFix.last
    assert_equal ['fila', 'sem_alteracao', 'Criação no Correios (atacado Honey) · pedido de atacado #166'], [fix.kind, fix.status, fix.subject]
    sent = JSON.parse(WebMock::RequestRegistry.instance.requested_signatures.hash.keys.find { |r| r.uri.to_s.include?('openai') }.body)
    assert_includes sent.dig('messages', 0, 'content'), 'Filas: o que a IA não resolve sozinha' # regras da área fila
    assert_includes sent.dig('messages', 1, 'content'), 'historico_deste_erro'
  end

  test 'IA manda aguardar: não registra correção nem chama a IA de novo logo em seguida' do
    failing(:send_xml, 'Timeout na comunicação com os Correios')
    openai_answers(diagnosis: 'Instabilidade passageira.', confidence: 0.9, action: 'aguardar', campo: '', valor: '')
    Ai::QueueDoctor.stub(:wait_on_routine!, true) do
      assert_no_difference(-> { AiFix.count }) { run_with_tiny { Ai::QueueDoctor.run_pending } }
    end
    Ai::QueueDoctor.stub(:waiting_on_routine?, true) { assert_empty Ai::QueueDoctor.new.stuck }
  end

  test 'IA completa um campo do endereço só com valor conferido' do
    failing(:send_xml, 'Destinatário sem número no endereço', order_correios_id: '1')
    openai_answers(diagnosis: 'Falta o número.', confidence: 0.9, action: 'completar_endereco', campo: 'cep', valor: '99999-999')
    stub_request(:get, 'https://viacep.com.br/ws/99999999/json/').to_return(status: 200, body: { erro: true }.to_json)

    run_with_tiny { Ai::QueueDoctor.run_pending }

    assert_equal 'sem_alteracao', AiFix.last.status
    assert_nil AddressCorrection.for(921_043_578)
  end

  test 'sugestão da equipe num caso de fila grava o endereço e vira regra aprendida da área fila' do
    user = admin!
    fix = AiFix.create!(kind: 'fila', status: 'sem_alteracao', source: 'ia', subject: 'Emissão da nota (site) · pedido Tiny 921043578', summary: 'Não corrigiu.')

    done = Ai::Learning.suggest!(fix, user: user, note: 'Bairro de Divinópolis sem bairro no CEP: use Centro.', values: { bairro: 'Centro' })

    assert_includes done, 'Já corrigi no Tiny'
    assert_equal 'Centro', AddressCorrection.for(921_043_578).bairro
    rule = AiRule.last
    assert_equal %w[aprendido fila], [rule.source, rule.areas]
  end

  test 'o radar mostra os pedidos parados nas filas, fora a espera dos Correios' do
    failing(:emission_invoice, 'Erro estranho do Tiny')
    failing(:send_xml, 'Pedido informado (1) indisponível para faturamento ou já faturado.', order_correios_id: '2', tiny_order_id: 921_000_002)

    cases = Ai::Radar.new.queue_cases
    assert_equal ['Emissão da nota (site) · pedido Tiny 921043578'], cases.map(&:title)
    assert_equal 'aguardando', cases.first.state
  end

  test 'pedido do atacado parado na fila liga para o pedido (antes o radar dava 500 com o id solto)' do
    user = User.create!(name: 'U', email: "u#{SecureRandom.hex(3)}@example.com", password: 'password123')
    order = B2bOrder.new(kind: :stock_transfer, user:, client: Client.create!(responsible_name: 'Cliente'))
    order.b2b_order_items.build(sku: 'S', quantity: 1, price: 1)
    order.save!(validate: false)
    failing(:create_correios_order_honey, 'Correios 500: detached entity', tiny_order_id: nil, order_correios_id: nil)
    Attempt.where(kinds: :create_correios_order_honey).update_all(b2b_order_id: order.id)

    link = Ai::Radar.new.queue_cases.first.link
    assert_equal [:order, order], link
  end

  # Pedido parado em que a rotina parou de tentar (última tentativa há 5 horas).
  def stopped(kind, text, tiny_order_id: 921_075_805, id_nota_fiscal: nil)
    4.times do |i|
      Attempt.create!(kinds: kind, status: :error, tiny_order_id:, order_correios_id: nil, message: text, id_nota_fiscal:,
                      created_at: (8 - i).hours.ago)
    end
  end

  def with_tiny(pedido, nota: nil, &block)
    Tiny::Orders.stub(:obtain_order, ->(*) { { pedido: } }) do
      Tiny::Invoices.stub(:obtain_invoice, ->(*) { nota }, &block)
    end
  end

  test 'pedido cancelado no Tiny sai do radar e o caso aberto vira superado' do
    with_fake_redis { cancelled_in_tiny_leaves_radar }
  end

  def cancelled_in_tiny_leaves_radar
    stopped(:create_correios_order, 'Produto(s) informado(s) não existe(m) no estoque: TAI-1435-P')
    fix = AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Criação no Correios (site) · pedido Tiny 921075805', summary: 'x')

    # A rotina confere no Tiny; a tela (radar) só lê o que ela conferiu.
    with_tiny({ situacao: 'Cancelado', numero_ecommerce: '76887' }) do
      assert_empty Ai::QueueDoctor.new.stuck(skip_tried: false)
    end
    assert_equal 'superado', fix.reload.status
    Tiny::Orders.stub(:obtain_order, ->(*) { raise 'a tela não chama o Tiny' }) { assert_empty Ai::Radar.new.queue_cases }
  end

  test 'nota de outra nota vinculada ao pedido já autorizada no Tiny: não precisa de alguém' do
    stopped(:emission_invoice, 'Erro estranho do Tiny', id_nota_fiscal: 111)
    with_tiny({ situacao: 'Faturado', id_nota_fiscal: '222' }, nota: { numero: '037784', situacao: '6' }) do
      Tiny::Invoices.stub(:authorized?, true) { assert_empty Ai::QueueDoctor.new.stuck(skip_tried: false) }
    end
  end

  test 'pedido cancelado na Shopify sai do radar' do
    stopped(:create_correios_order, 'Erro estranho do Correios')
    doctor = Ai::QueueDoctor.new
    with_tiny({ situacao: 'Aprovado', numero_ecommerce: '76887' }) do
      doctor.stub(:shopify_state, { 'cancelledAt' => '2026-12-07T19:52:05Z' }) do
        assert_empty doctor.stuck(skip_tried: false)
      end
    end
  end

  test 'pedido parado de verdade continua no radar depois da conferência' do
    stopped(:create_correios_order, 'Erro estranho do Correios')
    doctor = Ai::QueueDoctor.new
    with_tiny({ situacao: 'Aprovado', numero_ecommerce: '76887' }) do
      doctor.stub(:shopify_state, { 'cancelledAt' => nil, 'displayFulfillmentStatus' => 'UNFULFILLED' }) do
        assert_equal 1, doctor.stuck(skip_tried: false).size
      end
    end
  end
  test 'fila inteira caindo por conexão vira um aviso só, sem caso por pedido nem IA' do
    admin!
    3.times { |i| failing(:create_correios_order, 'Connection reset by peer - SSL_read', tiny_order_id: 921_100_000 + i, order_correios_id: nil) }

    assert_difference(-> { AiFix.count }, 1) { Ai::QueueDoctor.run_pending }
    fix = AiFix.last
    assert_equal 'falhou', fix.status
    assert_equal Ai::QueueDoctor.outage_subject('create_correios_order'), fix.subject
    assert_match(/fila inteira/, fix.summary)
    assert_not_requested :post, OPENAI

    # Rodada seguinte: o aviso aberto não se repete.
    assert_no_difference(-> { AiFix.count }) { Ai::QueueDoctor.run_pending }

    # A fila voltou a passar: o aviso vira "Resolvido depois".
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 921_100_009, created_at: 1.minute.ago)
    Ai::QueueDoctor.run_pending
    assert_equal 'superado', fix.reload.status
  end

  test 'queda: o aviso fecha quando a conexão volta, mesmo sem sucesso (XML na espera dos Correios)' do
    3.times { |i| failing(:send_xml, 'Falha ao enviar o XML aos Correios: Errno::ECONNRESET', tiny_order_id: 921_200_000 + i, order_correios_id: nil) }
    Ai::QueueDoctor.run_pending
    fix = AiFix.find_by!(subject: Ai::QueueDoctor.outage_subject('send_xml'))

    Attempt.create!(kinds: :send_xml, status: :error, tiny_order_id: 921_200_000, created_at: 1.minute.ago,
                    message: 'Pedido informado (25455208) indisponível para faturamento ou já faturado.')
    Ai::QueueDoctor.run_pending
    assert_equal 'superado', fix.reload.status
  end

  test 'erro de conexão num pedido só, com os outros passando: aguarda a rotina, não chama a IA' do
    failing(:create_correios_order, 'Connection reset by peer - SSL_read', order_correios_id: nil)
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 921_100_009, created_at: 5.minutes.ago)

    run_with_tiny { assert_no_difference(-> { AiFix.count }) { Ai::QueueDoctor.run_pending } }
    assert_not_requested :post, OPENAI
  end

  test 'a IA recebe o CEP conferido: CEP único da cidade é válido; CEP inexistente vem com os CEPs da rua' do
    doctor = Ai::QueueDoctor.new
    check = doctor.send(:cep_check, ADDRESS)
    assert_equal true, check[:existe]
    assert_equal true, check[:cep_unico_da_cidade]
    assert_equal true, check[:mesma_cidade_do_pedido]
    assert_nil check[:ceps_da_rua]

    stub_request(:get, 'https://viacep.com.br/ws/35500999/json/').to_return(status: 200, body: { erro: true }.to_json)
    stub_request(:get, %r{viacep\.com\.br/ws/MG/Divin}).to_return(status: 200, body: [{ cep: '35500-123', logradouro: 'Rua das Flores', bairro: 'Centro' }].to_json)
    check = doctor.send(:cep_check, ADDRESS.merge(cep: '35500999'))
    assert_equal false, check[:existe]
    assert_equal '35500-123', check[:ceps_da_rua].first['cep']
  end
  test 'radar: lista das filas vem do retrato, sem chamar o Tiny na tela' do
    with_fake_redis { radar_snapshot }
  end

  def radar_snapshot
    failing(:create_correios_order, 'Erro qualquer do Correios', tries: 4, order_correios_id: nil)
    Attempt.where(tiny_order_id: 921_043_578).update_all(created_at: 5.hours.ago) # parou há horas: conferiria o Tiny

    cases = Tiny::Orders.stub(:obtain_order, ->(*) { raise 'a tela não pode chamar o Tiny' }) { Ai::QueueDoctor.radar_cases }
    assert_equal [921_043_578], cases.map(&:tiny_order_id)
    assert $redis.exists?(Ai::QueueDoctor::RADAR_KEY)
    Attempt.delete_all # a segunda leitura vem do retrato, não do banco
    again = Tiny::Orders.stub(:obtain_order, ->(*) { raise 'a tela não pode chamar o Tiny' }) { Ai::QueueDoctor.radar_cases }
    assert_equal cases.map(&:subject), again.map(&:subject)
    assert_kind_of Time, again.first.since
  end

  test 'GPT-5/6 e o-series não recebem temperature; gpt-4.1 recebe' do
    assert_nil Ai::OpenAi.tuned({ model: 'gpt-6.3-astra' }, 0)[:temperature]
    assert_nil Ai::OpenAi.tuned({ model: 'o4-mini' }, 0)[:temperature]
    assert_equal 0, Ai::OpenAi.tuned({ model: 'gpt-4.1' }, 0)[:temperature]
  end
end
