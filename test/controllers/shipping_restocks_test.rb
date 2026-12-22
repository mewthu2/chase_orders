require 'test_helper'
require 'minitest/mock'

# Pendências › O que falta: saldo no outro armazém e a transferência gerada com um clique, nos dois sentidos.
class ShippingRestocksTest < ActionDispatch::IntegrationTest
  setup do
    @admin = User.create!(name: 'Admin Reposicao', email: 'admin_rep@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    Product.create!(sku: 'TAI-1-P', shopify_product_name: 'Legging Taiti', cost: '100')
    Product.create!(sku: 'TOP-2-M', shopify_product_name: 'Top Jockey')
    sign_in @admin
  end

  def with_stock(stocks, accounts = [])
    fake = lambda do |skus, account:|
      accounts << account
      skus.index_with { |sku| stocks[sku] }
    end
    B2bStockAvailability.stub(:correios_stocks, fake) { yield }
  end

  def items(*rows) = rows.each_with_index.to_h { |(sku, quantity, selected), i| [i.to_s, { sku: sku, quantity: quantity, selected: selected }.compact] }

  test 'mostra o saldo livre do outro armazem e so deixa marcar o que da para transferir' do
    StockReservation.create!(account: :b2b, tiny_order_id: '1', sku: 'TAI-1-P', quantity: 2, source: 'sale')
    accounts = []
    with_stock({ 'TAI-1-P' => 5, 'TOP-2-M' => 9, 'SEM-3' => 0 }, accounts) do
      get shipping_restock_path(channel: 'b2c', items: items(['TAI-1-P', 1], ['TOP-2-M', 1], ['SEM-3', 1], ['CAIU-4', 1]))
    end
    assert_response :success
    assert_equal [:b2b], accounts
    assert_select 'turbo-frame#restock .pd-sku.is-ok', 1
    assert_select '.pd-sku.is-ok', text: /TAI-1-P.*3 no Log02/m
    assert_select '.pd-sku', text: /TOP-2-M.*sem custo/m
    assert_select '.pd-sku', text: /SEM-3.*Também não tem no Log02/m
    assert_select '.pd-sku', text: /CAIU-4.*não respondeu/m
    assert_select 'button', text: /Gerar transferência B2B → B2C/
  end

  test 'gera a transferencia B2B para B2C so com o marcado, por 70% do custo, esperando a aprovacao' do
    with_stock({ 'TAI-1-P' => 5 }) do
      assert_difference 'B2bOrder.count', 1 do
        post shipping_restock_path, params: { channel: 'b2c', items: items(['TAI-1-P', 2, '1'], ['TOP-2-M', 1]) }
      end
    end
    order = B2bOrder.last
    assert_redirected_to edit_b2c_transfer_path(order)
    assert order.b2c_transfer? && order.b2b_to_b2c? && order.transfer? && order.aberto?
    assert_equal 'review', order.log_stage
    assert_equal [['TAI-1-P', 'Legging Taiti', 2, 70.0]], order.b2b_order_items.map { |i| [i.sku, i.name, i.quantity, i.price.to_f] }
    assert_equal @admin, order.user
  end

  test 'falta no Log02 gera B2C para B2B olhando o Log03' do
    accounts = []
    with_stock({ 'TAI-1-P' => 5 }, accounts) { post shipping_restock_path, params: { channel: 'b2b', items: items(['TAI-1-P', 1, '1']) } }
    assert_equal [:b2c], accounts
    assert B2bOrder.last.b2c_to_b2b?
  end

  test 'nao gera duas vezes para o mesmo produto, nem acima do saldo, nem sem nada marcado' do
    with_stock({ 'TAI-1-P' => 5 }) do
      post shipping_restock_path, params: { channel: 'b2c', items: items(['TAI-1-P', 1, '1']) }
      first = B2bOrder.last
      assert_no_difference('B2bOrder.count') { post shipping_restock_path, params: { channel: 'b2c', items: items(['TAI-1-P', 1, '1']) } }
      assert_match "transferência ##{first.id}", flash[:alert]
      get shipping_restock_path(channel: 'b2c', items: items(['TAI-1-P', 1]))
      assert_select ".pd-sku a[href='#{edit_b2c_transfer_path(first)}']", text: /##{first.id}/

      first.destroy!
      HoneyB2bLog.sync_reservations!
      assert_no_difference 'B2bOrder.count' do
        post shipping_restock_path, params: { channel: 'b2c', items: items(['TAI-1-P', 6, '1']) }
        assert_match 'disponível 5', flash[:alert]
        post shipping_restock_path, params: { channel: 'b2c', items: items(['TAI-1-P', 1]) }
        assert_match 'Escolha', flash[:alert]
      end
    end
  end

  test 'quem nao acessa as transferencias nao ve nem gera' do
    delete destroy_user_session_path
    user = User.create!(name: 'Sem acesso', email: 'sem_rep@example.com', password: 'password123')
    sign_in user
    with_stock({ 'TAI-1-P' => 5 }) do
      assert_no_difference('B2bOrder.count') { post shipping_restock_path, params: { channel: 'b2c', items: items(['TAI-1-P', 1, '1']) } }
    end
    assert_response :redirect
  end
end
