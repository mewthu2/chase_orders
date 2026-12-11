require 'test_helper'
require 'webmock/minitest'

class Ai::StockToolsTest < ActiveSupport::TestCase
  ESTOQUE = %r{/efulfillment/v1/produtos/.+/estoque}

  def setup
    @user = User.create!(name: 'Admin Estoque', email: 'admin_estoque@example.com', password: 'password123')
    Rails.cache.clear
    WebMock::RequestRegistry.instance.reset! # conta só as consultas ao Correios deste teste
    @tools = Ai::StockTools.new(@user)
    @env = %w[CORREIOS_ESTOQUE CORREIOS_CARTAO_POSTAGEM_2 TOKEN_LOG_PRODUCTION2 CORREIOS_CARTAO_POSTAGEM TOKEN_LOG_PRODUCTION].to_h { |k| [k, ENV[k]] }
    ENV['CORREIOS_ESTOQUE'] = 'https://apps.correios.com.br/efulfillment/v1/produtos/'
    %w[CORREIOS_CARTAO_POSTAGEM_2 TOKEN_LOG_PRODUCTION2 CORREIOS_CARTAO_POSTAGEM TOKEN_LOG_PRODUCTION].each { |k| ENV[k] = 'x' }
  end

  def teardown
    @env.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end

  def run_tool(name, args) = JSON.parse(@tools.call(name, args))

  def stub_stock(map)
    stub_request(:get, ESTOQUE).to_return do |req|
      sku = req.uri.path.split('/')[-2]
      total = map.fetch(sku, 0)
      { status: 200, body: { total:, reservado: 0, disponivel: total }.to_json }
    end
  end

  test 'estoque do Log02 desconta os pedidos que ainda não foram criados no Correios' do
    Product.create!(sku: 'LEG-1-P', shopify_product_name: 'Legging Um', option1: 'P')
    Product.create!(sku: 'LEG-1-M', shopify_product_name: 'Legging Um', option1: 'M')
    Product.create!(sku: 'TOP-9-G', shopify_product_name: 'Top Nove', option1: 'G')
    StockReservation.create!(account: :b2b, tiny_order_id: 'H10', sku: 'LEG-1-P', quantity: 3, source: 'sale')
    StockReservation.create!(account: :b2b, tiny_order_id: 'H11', sku: 'LEG-1-M', quantity: 7, source: 'stock_transfer')
    StockReservation.create!(account: :b2c, tiny_order_id: '999', sku: 'LEG-1-P', quantity: 50, source: 'b2c_orders') # outro estoque
    stub_stock('LEG-1-P' => 10, 'LEG-1-M' => 5)

    out = run_tool('estoque_correios', 'conta' => 'b2b', 'skus' => [], 'filtro' => '', 'so_com_saldo' => true)

    assert_equal 'Correios Log02 (B2B / atacado)', out['estoque']
    assert_equal 2, out['linhas'] # TOP-9-G sem saldo nem reserva fica de fora
    rows = out['previa'].to_h { |r| [r[0], r] }
    assert_equal [10, 3, 7], rows['LEG-1-P'].values_at(6, 7, 8)
    assert_equal [5, 7, -2], rows['LEG-1-M'].values_at(6, 7, 8)
    assert_equal 5, out.dig('totais', 'disponivel_real')
    assert_equal 1, out.dig('totais', 'skus_com_disponivel_real_negativo')
    assert_requested :get, ESTOQUE, times: 3
  end

  test 'planilha, CSV e PDF saem com todas as linhas do conjunto e com as colunas pedidas' do
    Product.create!(sku: 'LEG-1-P', shopify_product_name: 'Legging Um')
    stub_stock('LEG-1-P' => 4)
    ds = run_tool('estoque_correios', 'conta' => 'b2b', 'skus' => ['LEG-1-P'], 'filtro' => '', 'so_com_saldo' => false)['conjunto']

    %w[xlsx csv pdf].each do |format|
      out = run_tool('gerar_arquivo', 'formato' => format, 'titulo' => 'Estoque Log02', 'conjunto' => ds,
                                      'colunas' => ['SKU', 'Disponível real'], 'linhas' => [], 'observacao' => 'Disponível − reservado')
      assert out['ok'], out.inspect
      assert_match(/\Aestoque-log02-\d{8}-\d{4}\.#{format}\z/, out['arquivo'])
    end
    files = @tools.files
    assert_equal %w[xlsx csv pdf], files.map { |f| File.extname(f[:filename]).delete('.') }
    csv = files[1][:io].string
    assert_includes csv, "SKU;Disponível real"
    assert_includes csv, 'LEG-1-P;4'
    assert files[2][:io].string.start_with?('%PDF')

    assert_match 'expirou', run_tool('gerar_arquivo', 'formato' => 'xlsx', 'titulo' => 'x', 'conjunto' => 'ds999', 'colunas' => [], 'linhas' => [], 'observacao' => '')['erro']
  end

  test 'arquivo com linhas montadas pela IA' do
    out = run_tool('gerar_arquivo', 'formato' => 'pdf', 'titulo' => 'Resumo', 'conjunto' => '', 'colunas' => %w[Loja Peças],
                                    'linhas' => [['BH', 10], ['RJ', 5.5]], 'observacao' => '')
    assert_equal 2, out['linhas']
    assert @tools.files.first[:io].string.start_with?('%PDF')
  end

  test 'consulta livre lê só as tabelas liberadas e recusa escrita' do
    StockReservation.create!(account: :b2b, tiny_order_id: 'H10', sku: 'LEG-1-P', quantity: 3, source: 'sale')

    out = run_tool('consultar_banco', 'sql' => 'SELECT sku AS `SKU`, SUM(quantity) AS `Peças` FROM stock_reservations GROUP BY sku;', 'titulo' => 'Reservas')
    assert_equal ['SKU', 'Peças'], out['colunas']
    assert_equal [['LEG-1-P', 3]], out['previa']

    assert_match 'não liberada', run_tool('consultar_banco', 'sql' => 'SELECT id FROM api_users', 'titulo' => 'x')['erro']
    assert_match 'não liberada', run_tool('consultar_banco', 'sql' => 'SELECT p.sku FROM products p, ai_chat_messages m', 'titulo' => 'x')['erro']
    assert_match 'não liberada', run_tool('consultar_banco', 'sql' => 'SELECT sku FROM products WHERE id IN (SELECT id FROM `api_users`)', 'titulo' => 'x')['erro']
    assert_match 'SELECT', run_tool('consultar_banco', 'sql' => 'DELETE FROM products', 'titulo' => 'x')['erro']
    assert_match 'Só um comando', run_tool('consultar_banco', 'sql' => 'SELECT 1; DELETE FROM products', 'titulo' => 'x')['erro']
    assert_match 'Só leitura', run_tool('consultar_banco', 'sql' => 'SELECT sku FROM products FOR UPDATE', 'titulo' => 'x')['erro']
    # Palavras proibidas dentro de texto não atrapalham; funções como REPLACE e EXTRACT(… FROM …) funcionam.
    ok = run_tool('consultar_banco', 'sql' => "SELECT REPLACE(sku, '-', '') AS s, 'delete users' AS t, EXTRACT(YEAR FROM created_at) AS y FROM stock_reservations", 'titulo' => 'x')
    assert_equal [['LEG1P', 'delete users', Time.current.year]], ok['previa']
    assert_equal 1, StockReservation.count
  end

  test 'reservas pendentes por pedido e origem' do
    Product.create!(sku: 'LEG-1-P', shopify_product_name: 'Legging Um')
    StockReservation.create!(account: :b2b, tiny_order_id: 'H10', sku: 'LEG-1-P', quantity: 3, source: 'sale', customer_name: 'Loja X', order_date: Date.new(2026, 12, 1))
    StockReservation.create!(account: :b2b, tiny_order_id: 'H10', sku: 'TOP-2-M', quantity: 2, source: 'sale', customer_name: 'Loja X')

    out = run_tool('reservas_pendentes', 'conta' => 'b2b', 'sku' => '')

    assert_equal [1, 2, 5], out.values_at('pedidos', 'itens', 'pecas')
    assert_equal ['Honey #10', 'Pedidos de Atacado', 'Loja X', '01/12/2026', nil, 'LEG-1-P', 'Legging Um', 3], out['previa'].find { |r| r[5] == 'LEG-1-P' }
  end

  # ---- regras do sistema que o agente usa ----

  def b2b_order(kind: :sale, status: :aprovado, created_at: Time.zone.local(2026, 11, 10, 10), items: [['LEG-1-P', 2, 100, 10]], **attrs)
    client = (@client ||= Client.create!(responsible_name: 'Cliente Fit', business_name: 'Loja Fit Ltda', registration: '25.405.327/0001-74'))
    target = kind == :sale ? { client: } : { transfer_location: TransferLocation.create!(name: 'Loja BH', registration: '25.405.327/0001-74', street: 'Rua A', number: '1',
                                                                                         neighbourhood: 'B', city: 'BH', state: 'MG', zip: '30000-000'), price_list: :transfer, receiver_name: 'Maria' }
    order = B2bOrder.new({ kind:, user: @user, status:, created_at: }.merge(target).merge(attrs))
    items.each { |sku, qty, price, discount| order.b2b_order_items.build(sku:, name: sku, quantity: qty, price:, discount:) }
    order.save!
    order
  end

  test 'pedidos do Log02 com o total do Honey: desconto por peça, desconto do pedido e cancelado fora' do
    b2b_order(items: [['LEG-1-P', 2, 100, 10], ['TOP-1-M', 1, 50, 0]], order_discount: 10, salesperson_name: 'Dani') # (90×2 + 50) − 10 = 220
    b2b_order(items: [['LEG-1-P', 5, 100, 0]], status: :cancelado)
    b2b_order(kind: :stock_transfer, items: [['LEG-1-P', 3, 20, 0]])
    b2b_order(items: [['LEG-1-P', 1, 100, 0]], created_at: Time.zone.local(2026, 10, 31, 23)) # fora do período

    out = run_tool('pedidos_log02', 'tipo' => '', 'de' => '2026-11-01', 'ate' => '2026-11-30', 'incluir_cancelados' => false, 'cliente' => '')

    assert_equal [2, 1, 6], out.values_at('pedidos', 'cancelados_fora_dos_totais', 'pecas')
    assert_equal 220.0, out.dig('por_tipo', 'Atacado', 'total')
    assert_equal 'Dani', out['por_consultor'].first['consultor']
    assert_equal 'Loja BH', out['por_destino'].find { |d| d['tipo'] == 'Abastecimento' }['destino']
  end

  test 'conferir pedido usa a conta do Honey ao salvar: não desconta a reserva do próprio pedido' do
    order = b2b_order(items: [['LEG-1-P', 4, 100, 0]])
    HoneyB2bLog.sync_reservations!
    assert_equal 4, StockReservation.where(tiny_order_id: "H#{order.id}").sum(:quantity).to_i
    stub_stock('LEG-1-P' => 4)

    out = run_tool('conferir_pedido_log02', 'numero' => order.id.to_s)

    assert out.dig('estoque', 'atende_inteiro')
    assert_equal 4, out.dig('estoque', 'itens', 0, 'disponivel_para_este_pedido')
  end

  test 'escadinha: disponível para o abastecimento respeita as reservas do atacado; o site não vê as de baixo' do
    Product.create!(sku: 'LEG-1-P', shopify_product_name: 'Legging Um')
    StockReservationPriority.save_levels!('sale' => 1, 'b2c_transfer' => 2, 'stock_transfer' => 3)
    StockReservation.create!(account: :b2b, tiny_order_id: 'H1', sku: 'LEG-1-P', quantity: 3, source: 'sale')
    StockReservation.create!(account: :b2b, tiny_order_id: 'H2', sku: 'LEG-1-P', quantity: 2, source: 'stock_transfer')
    StockReservation.create!(account: :b2c, tiny_order_id: 'H3', sku: 'LEG-1-P', quantity: 4, source: 'b2c_to_b2b') # degrau 2 no Log03
    stub_stock('LEG-1-P' => 10)

    atacado = run_tool('estoque_correios', 'conta' => 'b2b', 'skus' => ['LEG-1-P'], 'filtro' => '', 'so_com_saldo' => false, 'para_origem' => 'sale')
    assert_equal [5, 7], atacado['previa'][0].values_at(8, 9) # real = 10 − 5; para o atacado (degrau 1) só conta a dele
    abastecimento = run_tool('estoque_correios', 'conta' => 'b2b', 'skus' => ['LEG-1-P'], 'filtro' => '', 'so_com_saldo' => false, 'para_origem' => 'stock_transfer')
    assert_equal 5, abastecimento['previa'][0][9]
    site = run_tool('estoque_correios', 'conta' => 'b2c', 'skus' => ['LEG-1-P'], 'filtro' => '', 'so_com_saldo' => false, 'para_origem' => '')
    assert_equal ['Vai para o site (Shopify)', 10], [site['colunas'].last, site['previa'][0].last]
  end

  test 'transferências entre lojas com a situação geral calculada pelas remessas' do
    dest = Location.create!(slug: 'lagoa_seca', name: 'Lagoa Seca', shopify_location_id: '1')
    origin = Location.create!(slug: 'bh_shopping', name: 'BH Shopping', shopify_location_id: '2')
    product = Product.create!(sku: 'SKU-1', shopify_product_name: 'Top', shopify_inventory_item_id: '9001')
    [%w[aprovada recebido], %w[aprovada reservado], %w[pendente aberto]].each do |approval, status|
      t = InternalTransfer.new(destination_location: dest, requested_by: @user, approval_status: approval)
      t.shipments.build(origin_location: origin, status:).items.build(product:, quantity: 2)
      t.save!
    end

    out = run_tool('transferencias_lojas', 'situacao' => [], 'desde' => '')

    assert_equal({ 'Concluída' => 1, 'Em andamento' => 1, 'Aguardando aprovação' => 1 }, out['por_situacao'])
    assert_equal 3, out.dig('por_destino_quem_pediu', 'Lagoa Seca', 'transferencias')
    assert_equal 1, run_tool('transferencias_lojas', 'situacao' => ['em_andamento'], 'desde' => '')['transferencias']
  end

  test 'nota de entrada só está colocada com as duas remessas autorizadas; a conferência aponta a divergência' do
    entry = StockEntry.create!(access_key: '3' * 44, number: 2191, supplier_name: 'MAHO', issued_at: 1.day.ago)
    entry.items.create!(position: 1, sku: 'MOL-1-P', quantity: 10)
    entry.placements.create!(side: 'log02', items: [['MOL-1-P', 6]])
    entry.placements.create!(side: 'log03', items: [['MOL-1-P', 3]])

    nota = run_tool('notas_de_entrada', 'numero' => '2191', 'limite' => 1)['notas'][0]

    assert_equal ['Em colocação', false, 1], [nota['situacao'], nota.dig('conferencia', 'bate'), nota.dig('conferencia', 'skus_divergentes')]
    assert_equal({ 'sku' => 'MOL-1-P', 'nota' => 10, 'log02' => 6, 'log03' => 3, 'diferenca' => -1 }, nota.dig('conferencia', 'exemplos', 0))
    painel = run_tool('pontos_de_atencao', {})
    assert_equal 2191, painel.dig('notas_de_entrada_nao_colocadas', 0, 'numero')
  end

  test 'consulta livre vai a qualquer tabela, mas senha e token não saem' do
    assert_equal User.count, run_tool('consultar_banco', 'sql' => 'SELECT COUNT(*) AS n FROM users', 'titulo' => 'x')['previa'][0][0]
    assert_match 'Liste as colunas', run_tool('consultar_banco', 'sql' => 'SELECT * FROM users', 'titulo' => 'x')['erro']
    assert_match 'sensíveis', run_tool('consultar_banco', 'sql' => 'SELECT id, encrypted_password FROM users', 'titulo' => 'x')['erro']
    assert_match 'não liberada', run_tool('consultar_banco', 'sql' => 'SELECT COUNT(*) FROM api_users', 'titulo' => 'x')['erro']
    users = run_tool('descrever_tabelas', 'tabelas' => ['users'])['users']
    assert_includes users['colunas_ocultas'], 'encrypted_password'
    assert_not users['colunas'].any? { |c| c.start_with?('encrypted_password') }
  end

  test 'manual do Honey acha a tela e as ações pelo assunto' do
    out = run_tool('manual_do_honey', 'busca' => 'retirada de estoque reverter')
    tela = out['telas'].first
    assert_equal ['loja-retirada', '/stock_withdrawals'], tela.values_at('id', 'path')
    assert_includes tela.dig('ajuda', 'actions').join(' '), 'Reverter'
    assert_match(/Loja Física › Retirada de Estoque \(\/stock_withdrawals\)/, Ai::HoneyManual.screens_index)
  end
end
