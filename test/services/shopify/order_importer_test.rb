require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'

class ShopifyOrderImporterTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  setup do
    @product = Product.create!(sku: 'WEBHOOK-SKU')
    @time = '2026-12-20T12:00:00Z'
  end

  def order_data(overrides = {})
    { 'id' => 101, 'created_at' => '2026-12-19T12:00:00Z', 'updated_at' => @time,
      'current_total_price' => '29.90', 'current_total_discounts' => '0.00',
      'note_attributes' => [], 'discount_codes' => [], 'financial_status' => 'paid',
      'fulfillment_status' => nil, 'cancelled_at' => nil, 'fulfillments' => [], 'refunds' => [],
      'customer' => { 'id' => 201, 'first_name' => 'Ana', 'phone' => '+5511999999999', 'updated_at' => @time },
      'line_items' => [line(301)] }.merge(overrides)
  end

  def line(id, overrides = {})
    { 'id' => id, 'sku' => @product.sku, 'price' => '29.90', 'quantity' => 1 }.merge(overrides)
  end

  test 'full webhook uses embedded data and repeated delivery creates one order and one item' do
    assert_difference ['Order.count', 'Customer.count', 'OrderItem.count'], 1 do
      2.times { Shopify::Orders.import_webhook_order!(order_data) }
    end
    order = Order.find_by!(shopify_order_id: '101')
    assert_equal 'Ana', order.customer.first_name
    assert_equal BigDecimal('29.90'), order.current_total_price
    assert_equal Time.iso8601(@time), order.shopify_updated_at
    assert_equal '301', order.order_items.sole.shopify_line_item_id
    assert_not_requested :get, /shopify/
  end

  test 'routine and webhook share canonical IDs and persistence' do
    Shopify::Orders.stub(:customer_data_for_import, order_data['customer']) do
      Shopify::Orders.create_or_update_order_from_shopify(order_data('id' => 'gid://shopify/Order/101'))
    end
    assert_no_difference ['Order.count', 'Customer.count', 'OrderItem.count'] do
      Shopify::Orders.import_webhook_order!(order_data)
    end
    assert_equal '101', Order.sole.shopify_order_id
    assert_not_requested :get, /shopify/
  end

  test 'two lines with the same SKU and two custom lines stay distinct across updates' do
    data = order_data('line_items' => [line(301), line(302), line(303, 'sku' => ''), line(304, 'sku' => nil)])
    order = Shopify::Orders.import_webhook_order!(data)
    assert_equal 4, order.order_items.count
    assert_equal 2, order.order_items.where(product_id: nil).count
    data['updated_at'] = '2026-12-20T12:01:00Z'
    data['line_items'][1]['quantity'] = 3
    assert_no_difference 'OrderItem.count' do
      Shopify::Orders.import_webhook_order!(data)
    end
    assert_equal 1, order.order_items.find_by!(shopify_line_item_id: '301').quantity
    assert_equal 3, order.order_items.find_by!(shopify_line_item_id: '302').quantity
  end

  test 'legacy SKU rows are adopted once without growing duplicate rows' do
    order = Order.create!(shopify_order_id: '101')
    original = order.order_items.create!(product: @product, sku: @product.sku, price: '29.90', quantity: 1)
    data = order_data('line_items' => [line(301), line(302)])
    assert_difference 'OrderItem.count', 1 do
      Shopify::Orders.import_webhook_order!(data)
    end
    assert_equal '301', original.reload.shopify_line_item_id
    assert_no_difference 'OrderItem.count' do
      Shopify::Orders.import_webhook_order!(data)
    end
  end

  test 'legacy payload without line IDs remains supported and does not duplicate same SKU lines' do
    data = order_data('line_items' => [line(301).except('id'), line(302).except('id')])
    Shopify::Orders.stub(:customer_data_for_import, data['customer']) do
      2.times { Shopify::Orders.create_or_update_order_from_shopify(data) }
    end
    assert_equal 2, Order.sole.order_items.count
    assert_equal [1, 1], Order.sole.order_items.pluck(:quantity)
  end

  test 'edited and removed lines are reconciled without deleting local audit rows' do
    order = Shopify::Orders.import_webhook_order!(order_data('line_items' => [line(301), line(302), line(303)]))
    original_ids = order.order_items.ids
    Shopify::Orders.import_webhook_order!(order_data('updated_at' => '2026-12-20T12:02:00Z',
      'line_items' => [line(301, 'price' => '12.50', 'quantity' => 3, 'current_quantity' => 2),
        line(303, 'current_quantity' => 0)]))
    assert_equal original_ids, order.order_items.order(:id).ids
    assert_equal ['12.5', 2, false], order.order_items.find_by!(shopify_line_item_id: '301').attributes.values_at('price', 'quantity', 'canceled')
    [302, 303].each do |id|
      item = order.order_items.find_by!(shopify_line_item_id: id.to_s)
      assert item.canceled?
      assert_equal 0, item.quantity
    end
  end

  test 'cancelled order flags items and stores provider state tracking and successful refund total' do
    data = order_data('cancelled_at' => @time, 'financial_status' => 'partially_refunded', 'fulfillment_status' => 'partial',
      'fulfillments' => [{ 'id' => 401, 'status' => 'success', 'tracking_number' => 'BR123', 'tracking_company' => 'Correios' }],
      'refunds' => [{ 'transactions' => [
        { 'id' => 501, 'kind' => 'refund', 'status' => 'success', 'amount' => '10.10' },
        { 'id' => 502, 'kind' => 'refund', 'status' => 'success', 'amount' => '2.05' },
        { 'id' => 503, 'kind' => 'refund', 'status' => 'pending', 'amount' => '7.00' },
        { 'id' => 504, 'kind' => 'sale', 'status' => 'success', 'amount' => '100.00' }
      ] }])
    order = Shopify::Orders.import_webhook_order!(data)
    assert order.order_items.sole.canceled?
    assert_equal 'partially_refunded', order.shopify_financial_status
    assert_equal 'partial', order.shopify_fulfillment_status
    assert_equal Time.iso8601(@time), order.shopify_cancelled_at
    assert_equal 'BR123', order.shopify_tracking.first['tracking_number']
    assert_equal BigDecimal('12.15'), order.shopify_refunded_amount
  end

  test 'an older snapshot or undated legacy polling cannot roll back a newer webhook' do
    order = Shopify::Orders.import_webhook_order!(order_data)
    older = order_data('updated_at' => '2026-12-20T11:59:59Z', 'financial_status' => 'pending', 'line_items' => [])
    Shopify::Orders.import_webhook_order!(older)
    Shopify::Orders.stub(:customer_data_for_import, older['customer']) do
      Shopify::Orders.create_or_update_order_from_shopify(older.except('updated_at'))
    end
    assert_equal 'paid', order.reload.shopify_financial_status
    assert_equal 1, order.order_items.sole.quantity
    assert_equal Time.iso8601(@time), order.shopify_updated_at
  end

  test 'a tied timestamp cannot undo payment, refund or cancellation in either import path' do
    paid = Shopify::Orders.import_webhook_order!(order_data)
    delayed = order_data('financial_status' => 'pending', 'current_total_price' => '0.00', 'line_items' => [])
    Shopify::Orders.stub(:customer_data_for_import, nil) do
      Shopify::Orders.create_or_update_order_from_shopify(delayed)
    end
    assert_equal 'paid', paid.reload.shopify_financial_status
    assert_equal BigDecimal('29.90'), paid.current_total_price
    assert_equal 1, paid.order_items.sole.quantity

    Shopify::Orders.import_webhook_order!(order_data('cancelled_at' => @time))
    Shopify::Orders.import_webhook_order!(order_data)
    assert_equal Time.iso8601(@time), paid.reload.shopify_cancelled_at
    assert paid.order_items.sole.canceled?
    Shopify::Orders.import_webhook_order!(order_data('financial_status' => 'refunded', 'cancelled_at' => @time,
      'refunds' => [{ 'transactions' => [{ 'kind' => 'refund', 'status' => 'success', 'amount' => '29.90' }] }]))
    Shopify::Orders.import_webhook_order!(order_data('cancelled_at' => @time))
    assert_equal 'refunded', paid.reload.shopify_financial_status
    assert_equal BigDecimal('29.90'), paid.shopify_refunded_amount
  end

  test 'preexisting duplicate orders do not block import or allow an older snapshot to win' do
    first = Order.create!(shopify_order_id: '101', shopify_updated_at: Time.iso8601(@time))
    second = Order.create!(shopify_order_id: '101', shopify_updated_at: Time.iso8601('2026-12-20T12:01:00Z'))
    assert_no_difference 'Order.count' do
      result = Shopify::Orders.import_webhook_order!(order_data)
      assert_equal first.id, result.id
    end
    assert_nil first.reload.shopify_financial_status
    Shopify::Orders.import_webhook_order!(order_data('updated_at' => '2026-12-20T12:02:00Z'))
    assert_equal 'paid', first.reload.shopify_financial_status
    assert_nil second.reload.shopify_financial_status
  end

  test 'partial order preserves omitted data and missing customer never unlinks an existing customer' do
    order = Shopify::Orders.import_webhook_order!(order_data)
    Shopify::Orders.import_webhook_order!('id' => 101, 'updated_at' => '2026-12-20T12:01:00Z', 'customer' => nil)
    assert_equal 'Ana', order.reload.customer.first_name
    assert_equal BigDecimal('29.90'), order.current_total_price
    assert_equal 'paid', order.shopify_financial_status
    assert_equal 1, order.order_items.count
  end

  test 'customer API outage during polling leaves the existing customer association intact' do
    order = Shopify::Orders.import_webhook_order!(order_data)
    Shopify::Orders.stub(:customer_data_for_import, ->(*) { raise IOError, 'offline' }) do
      Shopify::Orders.create_or_update_order_from_shopify(order_data('updated_at' => '2026-12-20T12:01:00Z', 'customer' => { 'id' => 201 }))
    end
    assert_equal 'Ana', order.reload.customer.first_name
    assert_equal Time.iso8601('2026-12-20T12:01:00Z'), order.shopify_updated_at
  end

  test 'ID-only webhook customer does not create an empty customer that bypasses the repair routine' do
    order = Shopify::Orders.import_webhook_order!(order_data('customer' => { 'id' => 201 }))
    assert_nil order.customer_id
    assert_empty Customer.all
    assert_not_requested :get, /shopify/
  end

  test 'a bad line raises for webhook retry and rolls back the entire order and customer' do
    data = order_data('line_items' => [line(301), line(302, 'price' => 'invalid')])
    assert_no_difference ['Order.count', 'Customer.count', 'OrderItem.count'] do
      assert_raises(ArgumentError) { Shopify::Orders.import_webhook_order!(data) }
    end
  end

  test 'failed edit does not advance watermark or partially overwrite existing items' do
    order = Shopify::Orders.import_webhook_order!(order_data)
    data = order_data('updated_at' => '2026-12-20T12:01:00Z', 'financial_status' => 'refunded',
      'line_items' => [line(301, 'quantity' => 8), line(302, 'quantity' => -1)])
    assert_raises(ArgumentError) { Shopify::Orders.import_webhook_order!(data) }
    assert_equal 'paid', order.reload.shopify_financial_status
    assert_equal Time.iso8601(@time), order.shopify_updated_at
    assert_equal 1, order.order_items.sole.quantity
  end

  test 'only Shopify identified custom items are exempt from product validation' do
    order = Order.create!(shopify_order_id: '101')
    assert_not order.order_items.build(sku: nil).valid?
    assert order.order_items.build(shopify_line_item_id: '301', sku: nil).valid?
  end

  test 'invalid IDs and repeated Shopify item IDs are rejected atomically' do
    assert_raises(ArgumentError) { Shopify::Orders.import_webhook_order!(order_data('id' => '101 OR 1=1')) }
    assert_no_difference ['Order.count', 'OrderItem.count'] do
      assert_raises(ArgumentError) { Shopify::Orders.import_webhook_order!(order_data('line_items' => [line(301), line(301)])) }
    end
  end

  test 'blank malformed and non-array discount metadata does not block the sale' do
    [nil, '', '  ', '{broken', '{}', 'null', '42', '[null, 42, {"description":"EXTRA"}]'].each do |metadata|
      data = order_data('discount_codes' => [{ 'code' => 'SHOPIFY' }], 'note_attributes' => [
        { 'name' => 'discount_codes', 'value' => 'POS' },
        { 'name' => 'order_discounts_info', 'value' => metadata }
      ])
      order = Shopify::Orders.import_webhook_order!(data)
      assert_includes order.discount_codes, 'SHOPIFY'
      assert_includes order.discount_codes, 'POS'
      assert_equal 1, order.order_items.count
      assert_equal '29.9', order.order_items.sole.price
    end
    assert_equal %w[SHOPIFY POS EXTRA], Order.sole.discount_codes
  end

  test 'missing POS notes do not reset operator location staff or payments' do
    fallback = Location.create!(name: 'Online', slug: 'log+')
    selected = Location.create!(name: 'Loja escolhida', slug: 'selected', shopify_location_id: '701')
    order = Shopify::Orders.import_webhook_order!(order_data)
    assert_equal fallback.id, order.location_id
    payments = [{ 'kind' => 'pix', 'amount' => '29.90' }]
    order.update!(location: selected, staff_id: 'operator-42', staff_name: 'Operadora', iglu_payments: payments)
    Shopify::Orders.import_webhook_order!(order_data('updated_at' => '2026-12-20T12:01:00Z'))
    assert_equal selected.id, order.reload.location_id
    assert_equal 'operator-42', order.staff_id
    assert_equal 'Operadora', order.staff_name
    assert_equal payments, order.iglu_payments
  end

  test 'malformed optional discount metadata does not erase previously known codes' do
    order = Shopify::Orders.import_webhook_order!(order_data('note_attributes' => [
      { 'name' => 'order_discounts_info', 'value' => '[{"description":"POS10"}]' }
    ]))
    Shopify::Orders.import_webhook_order!(order_data('updated_at' => '2026-12-20T12:01:00Z', 'note_attributes' => [
      { 'name' => 'order_discounts_info', 'value' => '{broken' }
    ]))
    assert_equal ['POS10'], order.reload.discount_codes
    assert_equal 1, order.order_items.count
  end

  test 'explicit POS notes still update location payments and discount descriptions' do
    selected = Location.create!(name: 'Loja', slug: 'selected', shopify_location_id: '701')
    order = Shopify::Orders.import_webhook_order!(order_data('note_attributes' => [
      { 'name' => 'location_ID', 'value' => '701' },
      { 'name' => 'staff_ID', 'value' => '42' },
      { 'name' => 'staff_name', 'value' => 'Ana' },
      { 'name' => 'iglu_payments', 'value' => '[{"kind":"pix","amount":"29.90"}]' },
      { 'name' => 'order_discounts_info', 'value' => '[{"description":"POS10"}]' }
    ]))
    assert_equal selected.id, order.location_id
    assert_equal '42', order.staff_id
    assert_equal 'pix', order.iglu_payments.first['kind']
    assert_equal ['POS10'], order.discount_codes
  end

  test 'an ID-less legacy refresh reuses known line identifiers and manual product links' do
    order = Shopify::Orders.import_webhook_order!(order_data)
    manually_selected = Product.create!(sku: 'LOCAL-ALIAS')
    item = order.order_items.sole
    item.update!(product: manually_selected)
    assert_no_difference 'OrderItem.count' do
      Shopify::Orders.import_webhook_order!(order_data('updated_at' => '2026-12-20T12:01:00Z',
        'line_items' => [line(301, 'price' => '15.05', 'quantity' => 2).except('id')]))
    end
    assert_equal '301', item.reload.shopify_line_item_id
    assert_equal manually_selected.id, item.product_id
    assert_equal '15.05', item.price
    assert_equal 2, item.quantity
    assert_not item.canceled?
  end

  test 'nonfinite and negative item prices fail atomically instead of reaching totals' do
    %w[NaN Infinity -Infinity -1.00].each do |price|
      assert_no_difference ['Order.count', 'OrderItem.count'] do
        assert_raises(ArgumentError) { Shopify::Orders.import_webhook_order!(order_data('line_items' => [line(301, 'price' => price)])) }
      end
    end
  end
end
