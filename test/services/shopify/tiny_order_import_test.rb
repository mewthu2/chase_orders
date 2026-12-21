# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

class TinyOrderImportTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  setup do
    @kind = 'bh_shopping'
    @header = { 'id' => '77101', 'nome_vendedor' => 'Loja teste', 'data_pedido' => '20/12/2026' }
    @items = [{ 'item' => { 'codigo' => 'TINY-SKU', 'valor_unitario' => '75.00', 'quantidade' => 2, 'id_produto' => 998 } }]
    @product = Product.create!(sku: 'TINY-SKU')
  end

  test 'a Tiny placeholder survives as audit only if Shopify arrives before the link' do
    provisional = import_tiny
    original_item = provisional.order_items.sole
    sale = snapshot(1)
    assert_not_equal provisional.id, sale.id
    receipt
    2.times { assert_equal sale.id, import_tiny.id }
    snapshot(1)
    assert_equal sale.id, Order.sole.id
    assert_equal BigDecimal('75'), Order.sum(:current_total_price)
    assert_equal 1, OrderItem.joins(:order).sum(:quantity)
    assert_equal sale.id, Order.unscoped.find(provisional.id).reconciled_into_order_id
    assert_equal 2, original_item.reload.quantity
    assert_equal 77_101, sale.reload.tiny_order_id
    assert_equal 'Loja teste', sale.tags
    assert_equal 2, sale.order_items.sole.tiny_original_quantity
    assert_equal 1, sale.order_items.sole.quantity
    assert_equal Date.new(2026, 12, 20), sale.order_items.sole.order_date_bh_shopping
  end

  test 'a linked Tiny order is adopted once and later polling never restores refunded quantities' do
    provisional = import_tiny
    receipt
    assert_equal provisional.id, import_tiny.id
    assert_equal provisional.id, snapshot(1).id
    assert_equal 1, import_tiny.order_items.sole.quantity
    snapshot(0, updated: '2026-12-20T12:01:00Z')
    2.times { import_tiny }
    assert_equal 1, Order.unscoped.count
    line = Order.sole.order_items.sole
    assert_equal 0, line.quantity
    assert line.canceled?
    assert_equal 2, line.tiny_original_quantity
    assert_equal '90901', line.shopify_line_item_id
    assert_equal @product.id, line.product_id
  end

  test 'Shopify first preserves repeated SKUs and price while attaching Tiny data to each line once' do
    @items << { 'item' => @items.first.fetch('item').merge('quantidade' => 1) }
    snapshot(1, extra: true)
    receipt
    2.times { import_tiny }
    assert_equal 1, Order.unscoped.count
    lines = Order.sole.order_items.order(:id)
    assert_equal [1, 1], lines.pluck(:quantity)
    assert_equal [2, 1], lines.pluck(:tiny_original_quantity)
    assert_equal ['75.0', '25.0'], lines.pluck(:price)
    assert_equal [77_101, 77_101], lines.pluck(:order_tiny_id)
    assert_equal 0, lines.where(canceled: true).count
  end

  test 'same Tiny ID at another location does not link to this store' do
    receipt(kind: 'lagoa_seca')
    snapshot(2)
    local = import_tiny
    assert_nil local.shopify_order_id
    assert_equal 2, Order.count
    assert_nil Order.find_by!(shopify_order_id: '88101').tiny_order_id
  end

  test 'conflicting receipts or customer associations are left for manual review' do
    customer = Customer.create!(shopify_customer_id: '96701')
    provisional = import_tiny
    provisional.update!(customer: customer)
    snapshot(1)
    receipt
    assert_nil import_tiny
    assert_nil provisional.reload.reconciled_into_order_id
    assert_equal customer.id, provisional.customer_id
    provisional.update!(customer: nil)
    receipt(id: '88102')
    assert_nil import_tiny
    assert_nil provisional.reload.shopify_order_id
    assert_equal 2, Order.count
  end

  test 'scheduled Tiny import uses the same reconciliation path with an existing GID' do
    order = snapshot(1)
    order.update!(shopify_order_id: 'gid://shopify/Order/88101')
    receipt
    Tiny::Orders.stub(:obtain_order, { 'pedido' => { 'itens' => @items } }) do
      Tiny::Orders.stub(:sleep, nil) do
        Tiny::Orders.process_orders('unused', [{ 'pedido' => @header }], @kind)
      end
    end
    assert_equal order.id, Order.sole.id
    assert_equal 77_101, order.reload.tiny_order_id
    assert_equal 1, order.order_items.sole.quantity
  end

  private

  def import_tiny
    Tiny::OrderImport.call(@kind, @header, @items)
  end

  def receipt(kind: @kind, id: '88101')
    Attempt.create!(status: :success, kinds: :transfer_tiny_to_shopify_order, tiny_order_id: @header['id'],
      requisition: 'Pedido Shopify criado com sucesso', tracking: "kind:#{kind}|shopify_order_id:#{id}")
  end

  def snapshot(quantity, updated: '2026-12-20T12:00:00Z', extra: false)
    line = { 'id' => 90_901, 'sku' => @product.sku, 'price' => '75.00', 'quantity' => 2, 'current_quantity' => quantity }
    lines = [line]
    lines << line.merge('id' => 90_902, 'price' => '25.00', 'quantity' => 1, 'current_quantity' => 1) if extra
    Shopify::Orders.import_webhook_order!(
      'id' => 88_101, 'created_at' => '2026-12-20T11:00:00Z', 'updated_at' => updated,
      'current_total_price' => (75 * quantity + (extra ? 25 : 0)).to_s, 'line_items' => lines
    )
  end
end
