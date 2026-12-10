require 'test_helper'
require 'webmock/minitest'

class Ai::StockToolsTest < ActiveSupport::TestCase
  ESTOQUE = %r{/efulfillment/v1/produtos/.+/estoque}

  def setup
    @user = User.create!(name: 'Admin Estoque', email: 'admin_estoque@example.com', password: 'password123')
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

    assert_match 'não liberada', run_tool('consultar_banco', 'sql' => 'SELECT email FROM users', 'titulo' => 'x')['erro']
    assert_match 'não liberada', run_tool('consultar_banco', 'sql' => 'SELECT p.sku FROM products p, users u', 'titulo' => 'x')['erro']
    assert_match 'não liberada', run_tool('consultar_banco', 'sql' => 'SELECT sku FROM products WHERE id IN (SELECT id FROM `users`)', 'titulo' => 'x')['erro']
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
end
