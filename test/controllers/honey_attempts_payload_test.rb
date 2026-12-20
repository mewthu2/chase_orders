require 'test_helper'

# Pedido feito no Honey não tem id no Tiny: as tentativas dele abrem por b2b_order_id, com o JSON enviado ao Correios.
class HoneyAttemptsPayloadTest < ActionDispatch::IntegrationTest
  def setup
    ENV['TINY_SELLS_URL'] = 'https://erp.tiny.com.br/vendas'
    @admin = User.create!(name: 'Admin Payload', email: 'admin_payload@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    sign_in @admin
    client = Client.create!(responsible_name: 'Lojista', business_name: 'Loja Payload Ltda', registration: '45.723.174/0001-10',
                            street: 'Rua B', number: '20', neighbourhood: 'Centro', city: 'Belo Horizonte', state: 'MG', zip: '31000-000')
    @order = B2bOrder.new(kind: :sale, user: @admin, client:, status: :aprovado, payment_method: 'boleto', freight_service: B2bOrder::SEDEX_12)
    @order.b2b_order_items.build(sku: 'SKU1', name: 'Legging', quantity: 2, price: 50)
    @order.save!
  end

  test 'the Honey order attempts open by b2b_order_id and show the JSON sent to Correios' do
    attempt = Attempt.create!(kinds: :create_correios_order_honey, b2b_order_id: @order.id, status: :fail, status_code: '400',
                              message: 'Erro ao consultar disponibilidade.')
    attempt.update!(requisition: JSON.pretty_generate({ codigoservico: '06599', servicosAdicionais: ['019'] }))
    Attempt.create!(kinds: :create_correios_order, tiny_order_id: 123, status: :fail, requisition: 'outro pedido')

    get verify_attempts_attempts_path(b2b_order_id: @order.id, channel: 'b2b')

    assert_response :success
    assert_includes response.body, '&quot;codigoservico&quot;: &quot;06599&quot;'
    refute_includes response.body, 'outro pedido'
  end

  test 'the Log02 creation queue links each Honey order to its attempts' do
    get order_correios_create_queue_b2b_dashboard_index_path

    assert_response :success
    assert_select "a[href='#{verify_attempts_attempts_path(b2b_order_id: @order.id, channel: 'b2b')}']"
  end
end
