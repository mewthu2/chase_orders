require 'test_helper'
require_relative '../support/finance_factory'

# Painel lateral do cliente no pedido de atacado: ver e editar o cadastro sem sair do pedido.
class ClientsDrawerTest < ActionDispatch::IntegrationTest
  def setup
    @admin = User.create!(name: 'Admin Drawer', email: 'admin_clients_drawer@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    sign_in @admin
    @client = Client.create!(responsible_name: 'Loja Drawer', registration: '25.405.327/0001-74', city: 'Belo Horizonte', state: 'MG')
  end

  test 'returns only the drawer form' do
    get client_path(@client, drawer: 1)

    assert_response :success
    assert_select 'form#clientDrawerForm[action=?]', client_path(@client)
    assert_select 'input[name="client[responsible_name]"][value=?]', 'Loja Drawer'
    assert_select 'button[type=submit]', text: /Salvar cliente/
    assert_no_match(/<html/, response.body)
  end

  test 'show without drawer goes to the edit screen' do
    get client_path(@client)
    assert_redirected_to edit_client_path(@client)
  end

  test 'updates the client by json' do
    patch client_path(@client), params: { client: { responsible_name: 'Loja Nova', street: 'Rua A' } }, as: :json

    assert_response :success
    body = JSON.parse(response.body)
    assert body['success']
    assert_equal 'Loja Nova', @client.reload.responsible_name
    assert_equal 'Rua A', @client.street
  end

  test 'returns the errors by json' do
    patch client_path(@client), params: { client: { responsible_name: '' } }, as: :json

    assert_response :unprocessable_entity
    assert_not JSON.parse(response.body)['success']
  end
end

class B2bOrderClientDrawerTest < ActionDispatch::IntegrationTest
  include FinanceFactory

  test 'the wholesale order edit screen has the client button and drawer' do
    admin = finance_user('Admin Drawer Pedido')
    admin.profiles << Profile.find(Profile::ADMIN)
    order = finance_order(user: admin, price: 200)
    sign_in admin

    get edit_b2b_order_path(order)

    assert_response :success
    assert_select 'button#clientEditBtn[data-pg-layer="clientDrawerHolder"]'
    assert_select '#clientDrawerHolder #clientDrawerContent'
  end
end
