require 'test_helper'

# Pendências dos envios (no lugar do Acompanhamento): só os pedidos travados, com o tipo do problema e o que o
# agente já fez; a espera normal do Correios e o rastreio dos primeiros dias não contam.
class ShippingPendenciesTest < ActionDispatch::IntegrationTest
  def setup
    @admin = User.create!(name: 'Admin Pendencias', email: 'admin_pend@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    @client = Client.create!(responsible_name: 'Lojista', business_name: 'Loja Pendente Ltda', registration: '45.723.174/0001-10')
    Rails.cache.clear
    sign_in @admin
  end

  def attempt(kind, status, tiny:, message: nil, at: 1.hour.ago, **attrs)
    Attempt.create!({ kinds: kind, status: status, tiny_order_id: tiny, message: message, created_at: at }.merge(attrs))
  end

  test 'Log03 mostra so os pedidos travados, um por pedido, com o problema e o agente' do
    attempt(:create_correios_order, :error, tiny: 900_000_001, message: 'Produto(s) informado(s) não existe(m) no estoque: TAI-1-P', at: 3.hours.ago)
    attempt(:create_correios_order, :error, tiny: 900_000_001, message: 'Produto(s) informado(s) não existe(m) no estoque: TAI-1-P')
    # Já criado depois do erro: não é pendência.
    attempt(:create_correios_order, :error, tiny: 900_000_002, message: 'Erro qualquer', at: 2.hours.ago)
    attempt(:create_correios_order, :success, tiny: 900_000_002)
    # Espera normal do Correios no XML: não é pendência.
    attempt(:send_xml, :fail, tiny: 900_000_003, message: 'Pedido indisponível para faturamento ou já faturado')
    # Rastreio que ainda não saiu, mas só há 1 hora: não é pendência.
    attempt(:get_tracking, :error, tiny: 900_000_004, message: 'Correios ainda não disponibilizou o código de rastreio')
    AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Criação no Correios (site) · pedido Tiny 900000001', summary: 'Falta estoque no armazém')

    get pendencies_dashboard_index_path
    assert_response :success
    assert_select "tr[data-pg-row='b2c-900000001']", 1
    assert_select "tr[data-pg-row='b2c-900000001']", text: /Sem estoque/
    assert_select "tr[data-pg-row='b2c-900000001']", text: /Precisa de alguém/
    %w[900000002 900000003 900000004].each { |id| assert_select "tr[data-pg-row='b2c-#{id}']", 0 }
    assert_select '.sb-link', text: /Pendências/
    # O agente no centro: o painel, o cartão em "Precisa de você" com o que fazer e o "Ensinar o agente".
    assert_select '.pd-agent h3', text: /Agente de Completude/
    assert_select '.pd-lane.is-person #pd-b2c-900000001', text: /Reponha o produto/
    assert_select '.pd-lane.is-person #pd-b2c-900000001 [data-pg-detail^=teach-]', 1
    assert_select "script[id^=teach-]", 1
  end

  test 'Log02 mostra o pedido do Honey travado na etapa com P e N e avisa dos que esperam aprovacao' do
    stuck = B2bOrder.new(kind: :sale, user: @admin, client: @client, status: :aprovado, correios_order_id: 777)
    stuck.b2b_order_items.build(sku: 'SKU1', name: 'Legging', quantity: 1, price: 10)
    stuck.save!(validate: false)
    Attempt.create!(kinds: :send_xml_honey, status: :error, b2b_order_id: stuck.id, error: 'NCM do SKU SKU1 em branco')
    review = B2bOrder.new(kind: :sale, user: @admin, client: @client)
    review.b2b_order_items.build(sku: 'SKU1', name: 'Legging', quantity: 1, price: 10)
    review.save!(validate: false)

    get pendencies_b2b_dashboard_index_path
    assert_response :success
    assert_select "tr[data-pg-row='b2b-#{stuck.id}']", text: /NCM/
    assert_select "tr[data-pg-row='b2b-#{stuck.id}'] a.pg-pn", text: 'P'
    assert_match '1 pedido esperando aprovação', response.body
    assert_select ".pd-lane.is-agent", text: /##{stuck.id}/ # NCM: o agente ainda não atuou, ele cuida
    assert_select "tr[data-pg-row='b2b-#{review.id}']", 0
  end

  test 'ensinar o agente pela tela volta para as pendencias' do
    fix = AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Criação no Correios (site) · pedido Tiny 900000009', summary: 'Não achei')
    post suggest_ai_fix_path(fix), params: { note: 'Use o bairro do ViaCEP quando o Correios recusar.', return_to: pendencies_dashboard_index_path }
    assert_redirected_to pendencies_dashboard_index_path
    post suggest_ai_fix_path(fix), params: { note: 'x', return_to: '//fora.com' }
    assert_redirected_to ai_fixes_path
  end

  test 'o tipo do problema sai do texto do erro' do
    problem = Shipping::Pendencies.method(:problem_for)
    assert_equal 'sem_rastreio', problem.call('Correios ainda não disponibilizou o código de rastreio')
    assert_equal 'nao_achado', problem.call('Correios respondeu 404: Número de Pedido não localizado: 1')
    assert_equal 'ncm', problem.call('NCM do SKU X em branco')
    assert_equal 'outro', problem.call('qualquer coisa')
  end
end
