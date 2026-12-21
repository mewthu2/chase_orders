require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'

# Importação das vendas da Shopify (Shopify::Orders.sync_shopify_orders_to_rails): usa o CHASE_ORDERS_TOKEN, o pedido
# entra mesmo quando o cliente não vem e rodada com metade ou mais dos pedidos falhando vira aviso no sino.
class ShopifyOrdersImportTest < ActiveSupport::TestCase
  # This suite creates its products and receives customers from WebMock.
  # Global placeholder fixtures reuse the same unique Shopify customer ID.
  self.fixture_table_names = []

  SHOP = 'https://chasebrasil.myshopify.com'.freeze

  setup do
    WebMock::RequestRegistry.instance.reset!
    @env = ENV.to_h.slice('CHASE_ORDERS_TOKEN')
    ENV['CHASE_ORDERS_TOKEN'] = 'token-chase-orders'
    %w[SKU-9001 SKU-9101 SKU-9102].each { |sku| Product.create!(sku:) }
  end

  teardown { ENV['CHASE_ORDERS_TOKEN'] = @env['CHASE_ORDERS_TOKEN'] }

  def shopify_order(id, customer_id: 55)
    { 'id' => id, 'created_at' => '2026-12-10T20:00:00-03:00', 'line_items' => [{ 'sku' => "SKU-#{id}", 'price' => '10.0', 'quantity' => 1 }],
      'note_attributes' => [], 'discount_codes' => [], 'current_total_price' => '10.0', 'current_total_discounts' => '0.0',
      'customer' => { 'id' => customer_id } }
  end

  def stub_orders(*orders)
    stub_request(:get, %r{#{SHOP}/admin/api/[^/]+/orders\.json})
      .to_return(status: 200, body: { orders: }.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  test 'pedido entra mesmo com a Shopify recusando o cliente, e a consulta usa o CHASE_ORDERS_TOKEN' do
    stub_orders(shopify_order(9001))
    stub_request(:get, %r{#{SHOP}/admin/api/[^/]+/customers/55\.json})
      .to_return(status: 403, body: { errors: '[API] API Access has been disabled' }.to_json, headers: { 'Content-Type' => 'application/json' })

    Shopify::Orders.stub(:sleep, nil) { Shopify::Orders.sync_shopify_orders_to_rails(from_date: '2026-11-26') }

    order = Order.find_by(shopify_order_id: '9001')
    assert order, 'o pedido devia ter entrado'
    assert_nil order.customer_id
    assert_equal ['SKU-9001'], order.order_items.pluck(:sku)
    assert_requested(:get, %r{/orders\.json}, headers: { 'X-Shopify-Access-Token' => 'token-chase-orders' })
    assert_requested(:get, %r{/customers/55\.json}, headers: { 'X-Shopify-Access-Token' => 'token-chase-orders' })
    assert_not AiFix.exists?(subject: Shopify::Orders::IMPORT_SUBJECT)
  end

  test 'rodada com a maioria dos pedidos falhando avisa, e a próxima sem erro fecha o aviso' do
    stub_request(:get, %r{#{SHOP}/admin/api/[^/]+/customers/})
      .to_return(status: 200, body: { customer: { id: 55, first_name: 'Ana' } }.to_json, headers: { 'Content-Type' => 'application/json' })
    stub_orders(shopify_order(9101), shopify_order(9102))
    Shopify::Orders.stub(:create_or_update_order_from_shopify, nil) do
      Shopify::Orders.stub(:sleep, nil) { Shopify::Orders.sync_shopify_orders_to_rails }
    end
    fix = AiFix.find_by(subject: Shopify::Orders::IMPORT_SUBJECT)
    assert_equal 'falhou', fix&.status
    assert_match '2 de 2 pedidos', fix.summary

    Shopify::Orders.stub(:sleep, nil) { Shopify::Orders.sync_shopify_orders_to_rails }
    assert_equal 'superado', fix.reload.status
    assert Order.exists?(shopify_order_id: '9101')
  end
end
