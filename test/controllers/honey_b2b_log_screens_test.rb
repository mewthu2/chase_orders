require 'test_helper'
require 'webmock/minitest'

# Telas do Log02 com os pedidos feitos no Honey (sem Tiny) e os formulários dos pedidos B2B.
class HoneyB2bLogScreensTest < ActionDispatch::IntegrationTest
  PEDIDO_URL = 'https://api.tiny.com.br/api2/pedido.incluir.php'.freeze

  def setup
    @admin = User.create!(name: 'Admin Log Honey', email: 'admin_log_honey@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    @client = Client.create!(responsible_name: 'Lojista', business_name: 'Loja Parceira Ltda', registration: '45.723.174/0001-10')
    @location = TransferLocation.create!(name: 'Loja Centro', registration: '25.405.327/0004-17', street: 'Rua A', number: '10',
                                         neighbourhood: 'Centro', city: 'BH', state: 'MG', zip: '30000-000')
    @carrier = Carrier.create!(name: 'MIX CARGO', registration: '34.028.316/0001-03', street: 'Rua T', number: '1',
                               neighbourhood: 'B', city: 'BH', state: 'MG', zip: '30000-000')
    ENV['TOKEN_TINY2_PRODUCTION'] = 'fake-token-tiny2'
    stub_request(:get, /api\.tiny\.com\.br/).to_return(body: { retorno: { status: 'Erro', codigo_erro: '20', erros: [{ erro: 'A consulta não retornou registros' }] } }.to_json)
    @tiny = stub_request(:post, PEDIDO_URL)
    sign_in @admin
  end

  def sale(**attrs)
    o = B2bOrder.new({ kind: :sale, user: @admin, client: @client, payment_method: 'pix', freight_service: 'SEDEX CORREIOS LOG+' }.merge(attrs))
    o.b2b_order_items.build(sku: 'SKU1', name: 'Legging', quantity: 2, price: 50)
    o.save!
    o
  end

  test 'Honey orders show up to be approved; approving sends them to the creation step, ignoring takes them out' do
    o = sale

    get order_correios_create_b2b_dashboard_index_path
    assert_select '#pgt-honey tbody tr', text: /##{o.id}.*Loja Parceira Ltda/m

    post approve_honey_order_b2b_dashboard_index_path(id: o.id)
    o.reload
    assert o.aprovado?
    assert_equal 'creation', o.log_stage

    post ignore_honey_order_b2b_dashboard_index_path(id: o.id)
    assert o.reload.log_ignored?
    assert_equal 'ignored', o.log_stage
  end

  test 'Pedidos de Atacado aprova o pedido ali mesmo e volta para a lista' do
    open_order = sale
    ignored = sale(log_ignored: true)
    approved = sale(status: :aprovado)
    in_correios = sale(correios_order_id: '100000001', status: :preparando_envio)
    from_tiny = sale(tiny_reference_id: '900000001')

    get b2b_orders_path
    [open_order, ignored].each { |o| assert_select 'form[action=?]', approve_honey_order_b2b_dashboard_index_path(id: o.id), 1 }
    [approved, in_correios, from_tiny].each { |o| assert_select 'form[action=?]', approve_honey_order_b2b_dashboard_index_path(id: o.id), 0 }

    list = b2b_orders_url(st: 'aberto')
    post approve_honey_order_b2b_dashboard_index_path(id: open_order.id), headers: { 'Referer' => list }
    assert_redirected_to list
    assert open_order.reload.aprovado?

    post approve_honey_order_b2b_dashboard_index_path(id: in_correios.id), headers: { 'Referer' => list }
    assert_redirected_to list
    assert in_correios.reload.preparando_envio?

    post approve_honey_order_b2b_dashboard_index_path(id: ignored.id)
    assert_redirected_to order_correios_create_b2b_dashboard_index_path
  end

  test 'Abastecimento e Transferência B2B → B2C também aprovam na própria lista; B2C → B2B não' do
    build = ->(**attrs) do
      o = B2bOrder.new(user: @admin, **attrs)
      o.b2b_order_items.build(sku: 'SKU1', name: 'Legging', quantity: 1, price: 10)
      o.tap { o.save!(validate: false) }
    end
    supply = build.call(kind: :stock_transfer, transfer_location: @location, price_list: :transfer, receiver_name: 'Maria')
    to_b2c = build.call(kind: :b2c_transfer, transfer_direction: :b2b_to_b2c)
    to_b2b = build.call(kind: :b2c_transfer, transfer_direction: :b2c_to_b2b)

    { supply => stock_transfers_url, to_b2c => b2c_transfers_url }.each do |o, list|
      get list
      assert_response :success
      assert_select 'form[action=?]', approve_honey_order_b2b_dashboard_index_path(id: o.id), 1
      assert_select 'form[action=?]', approve_honey_order_b2b_dashboard_index_path(id: to_b2b.id), 0
      post approve_honey_order_b2b_dashboard_index_path(id: o.id), headers: { 'Referer' => list }
      assert_redirected_to list
      assert o.reload.aprovado?
    end
  end

  test 'quem não tem a permissão de aprovar no Log02 não vê o botão em Pedidos de Atacado' do
    o = sale
    profile = Profile.create!(name: 'Só atacado')
    profile.screen_permissions.create!(screen_key: 'b2b_orders', actions: 'VCE')
    user = User.create!(name: 'Vendas', email: 'so_atacado@example.com', password: 'password123')
    user.profiles << profile
    sign_in user

    get b2b_orders_path
    assert_response :success
    assert_select 'form[action=?]', approve_honey_order_b2b_dashboard_index_path(id: o.id), 0
  end

  test 'o acompanhamento do Log02 filtra por tipo de pedido: B2B (atacado e abastecimento) ou B2C' do
    atacado = sale
    supply = B2bOrder.new(kind: :stock_transfer, user: @admin, transfer_location: @location, price_list: :transfer, receiver_name: 'Maria')
    supply.b2b_order_items.build(sku: 'SKU1', name: 'Legging', quantity: 1, price: 10)
    supply.save!(validate: false)
    b2c = B2bOrder.new(kind: :b2c_transfer, user: @admin, transfer_direction: :b2b_to_b2c)
    b2c.b2b_order_items.build(sku: 'SKU1', name: 'Legging', quantity: 1, price: 10)
    b2c.save!(validate: false)

    rows = ->(tipo) do
      get order_correios_tracking_b2b_dashboard_index_path(honey_tipo: tipo)
      assert_response :success
      css_select('#pgt-honey tbody tr').map { |tr| tr.text[/#(\d+)/, 1].to_i }.sort
    end
    assert_equal [atacado.id, supply.id, b2c.id].sort, rows.call(nil)
    assert_equal [atacado.id, supply.id].sort, rows.call('b2b')
    assert_equal [b2c.id], rows.call('b2c')
    assert_equal [atacado.id], rows.call('sale')
    assert_select 'select[name=honey_tipo] option', text: 'B2C (transferência B2B → B2C)'
  end

  test 'every Log02 screen lists the Honey orders of its step' do
    sale(status: :aprovado)
    sale(status: :preparando_envio, correios_order_id: 9)
    [order_correios_create_queue_b2b_dashboard_index_path, send_xml_b2b_dashboard_index_path, push_tracking_b2b_dashboard_index_path,
     order_correios_tracking_b2b_dashboard_index_path].each do |path|
      get path
      assert_response :success, path
      assert_select '#pgt-honey', 1, path
    end
  end

  test 'the edit page has no Send to Tiny anymore, only the Pedido and Nota fiscal tabs' do
    o = sale

    get edit_b2b_order_path(o)

    assert_no_match(/Enviar ao Tiny|Gerar nota fiscal no Tiny/, response.body)
    assert_select '.it-tabs [data-it-tab=nota]', text: /Nota fiscal/
    # Sem empresa emissora configurada, a aba avisa e leva à Configuração do atacado.
    assert_select '[data-it-panel=nota] .it-fiscal-card', text: /Escolha a empresa emissora/
    assert_select "[data-it-panel=nota] a[href='#{edit_b2b_setting_path}']"
  end

  test 'a supply by carrier is saved in Honey, without Tiny, with the carrier and no receiver needed' do
    post stock_transfers_path, params: { b2b_order: { transfer_location_id: @location.id, carrier_id: @carrier.id, receiver_name: '',
                                                      b2b_order_items_attributes: [{ sku: 'SKU1', name: 'Produto', quantity: 1, price: 10 }] } }

    order = B2bOrder.last
    assert order.stock_transfer_by_carrier?
    assert order.aberto?
    assert_not_requested @tiny
    assert_equal 1, StockReservation.reserved_for('SKU1', account: :b2b)
  end

  test 'a supply by hand still needs the receiver' do
    assert_no_difference 'B2bOrder.count' do
      post stock_transfers_path, params: { b2b_order: { transfer_location_id: @location.id, carrier_id: '', receiver_name: '',
                                                        b2b_order_items_attributes: [{ sku: 'SKU1', name: 'Produto', quantity: 1, price: 10 }] } }
    end
  end

  test 'a supply can go to another address just for this order, without changing the location' do
    post stock_transfers_path, params: { b2b_order: { transfer_location_id: @location.id, carrier_id: @carrier.id, receiver_name: '',
                                                      different_shipping_address: 'true', shipping_street: 'Rua Nova', shipping_number: '99',
                                                      shipping_neighbourhood: 'Funcionários', shipping_city: 'BH', shipping_state: 'MG', shipping_zip: '30130-000',
                                                      b2b_order_items_attributes: [{ sku: 'SKU1', name: 'Produto', quantity: 1, price: 10 }] } }

    order = B2bOrder.last
    assert order.different_shipping_address?
    assert_equal 'Rua Nova', order.shipping_street
    assert_equal 'Rua A', @location.reload.street

    get edit_stock_transfer_path(order)
    assert_select '#stockAddressChoice input[type=radio][value=true][checked]'
    assert_select '#shippingAddressSection input[name=?][value=?]', 'b2b_order[shipping_street]', 'Rua Nova'
  end

  test 'a supply without a new address uses the registered one' do
    get new_stock_transfer_path
    assert_select '#stockAddressChoice input[type=radio][value=false][checked]'
    assert_select '#transferLocationSelect[data-addresses*=?]', 'Rua A, 10'
  end
end
