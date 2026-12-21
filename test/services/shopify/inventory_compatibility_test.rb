# frozen_string_literal: true

require 'test_helper'
require 'webmock/minitest'

class ShopifyInventoryCompatibilityTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  URL = 'https://chasebrasil.myshopify.com/admin/api/2026-07/graphql.json'
  HEADERS = { 'Content-Type' => 'application/json' }.freeze
  LEVELS = %r{\Ahttps://chasebrasil\.myshopify\.com/admin/api/[^/]+/inventory_levels\.json}

  setup do
    @previous = ENV.values_at('CHASE_ORDERS_TOKEN', 'LOCATION_BH_SHOPPING')
    ENV['CHASE_ORDERS_TOKEN'] = 'synthetic-shopify-inventory'
    ENV['LOCATION_BH_SHOPPING'] = '222'
    @service = ShopifyInventoryService.new
    @product = Product.new(sku: 'SYN-001', shopify_inventory_item_id: '9001', stock_bh_shopping: '7')
    @read = stub_request(:post, URL).with { |req| JSON.parse(req.body)['query'].include?('query HoneyInventoryLevel') }
    @write = stub_request(:post, URL).with { |req| JSON.parse(req.body)['query'].include?('mutation inventorySetOnHandQuantities') }
  end

  teardown do
    ENV['CHASE_ORDERS_TOKEN'], ENV['LOCATION_BH_SHOPPING'] = @previous
  end

  test 'a throttle or timeout never reports zero and never sends a correction' do
    @read.to_return(status: 429, headers: HEADERS.merge('Retry-After' => '2'), body: { errors: 'throttled' }.to_json)
         .then.to_timeout
    2.times do
      result = @service.update_inventory(@product, 'bh_shopping', 0)
      assert_equal false, result[:success]
      assert_nil result[:already_correct]
    end
    assert_requested @read, times: 2
    assert_not_requested @write
    assert_equal 7, @product.stock_bh_shopping.to_i
  end

  test 'rejects unknown, untracked, incomplete and misdirected quantities' do
    @read.to_return(snapshot(on_hand: nil), snapshot(tracked: false), snapshot(location: '999'),
                    json(errors: [{ message: 'THROTTLED' }]), json(data: { inventoryItem: nil }))
    5.times { assert_equal false, @service.update_inventory(@product, 'bh_shopping', 0)[:success] }
    assert_not_requested @write
  end

  test 'zero is a real value only on a successful tracked on-hand read' do
    @read.to_return(snapshot(on_hand: 0))
    assert @service.update_inventory(@product, 'bh_shopping', 0)[:already_correct]
    assert_not_requested @write
  end

  test 'stock committed to other orders is not treated as zero and a stale write is not retried' do
    @read.to_return(snapshot(on_hand: 7, available: 0))
    @write.to_return(json(data: { inventorySetOnHandQuantities: { userErrors: [{ message: 'Stale quantity' }] } }))
    refute @service.update_inventory(@product, 'bh_shopping', 0)[:success]
    assert_requested @write, times: 1
    assert_equal 7, @product.stock_bh_shopping.to_i
  end

  test 'a correction includes a compare value and a unique operation key and requires Shopify confirmation' do
    @product.save!
    @read.to_return(snapshot(on_hand: 7, available: 0))
    @write.to_return(json(errors: [{ message: 'THROTTLED' }]),
                     json(data: { inventorySetOnHandQuantities: { userErrors: [] } }),
                     json(data: { inventorySetOnHandQuantities: { userErrors: [], inventoryAdjustmentGroup: { id: 'group' } } }))
    2.times do
      refute @service.update_inventory(@product, 'bh_shopping', 0)[:success]
      assert_equal 7, @product.reload.stock_bh_shopping.to_i
    end
    assert @service.update_inventory(@product, 'bh_shopping', 0)[:success]
    assert_equal 0, @product.reload.stock_bh_shopping.to_i
    assert_requested(:post, URL, times: 3) do |request|
      payload = JSON.parse(request.body)
      payload['query'].include?('@idempotent(key: $key)') && payload.dig('variables', 'key').present? &&
        payload.dig('variables', 'input', 'setQuantities') == [{
          'inventoryItemId' => 'gid://shopify/InventoryItem/9001', 'locationId' => 'gid://shopify/Location/222',
          'quantity' => 0, 'changeFromQuantity' => 7
        }]
    end
  end

  test 'batch availability preserves zero and untracked values but never masks an API failure' do
    levels = [{ inventory_item_id: 9001, location_id: 222, available: 0 },
              { inventory_item_id: 9002, location_id: 222, available: nil }]
    request = stub_request(:get, LEVELS).with(query: { inventory_item_ids: '9001,9002', location_ids: '222', limit: '250' })
      .to_return(json(inventory_levels: levels), json(errors: 'unavailable')).then.to_timeout
    ids = %w[9001 9002]
    assert_equal({ '9001' => 0, '9002' => nil }, @service.available_quantities('222', ids))
    assert_raises(ShopifyInventoryService::UnconfirmedInventory) { @service.available_quantities('222', ids) }
    assert_raises(StandardError) { @service.available_quantities('222', ids) }
    assert_requested request, times: 3
    assert_not_requested @write
  end

  private

  def snapshot(on_hand: 0, available: 0, tracked: true, location: '222')
    quantities = { on_hand: on_hand, available: available, committed: 0, incoming: 0 }
    level = { location: { id: "gid://shopify/Location/#{location}", name: 'Synthetic' },
              quantities: quantities.map { |name, value| { name: name.to_s, quantity: value } } }
    json(data: { inventoryItem: { id: 'gid://shopify/InventoryItem/9001', tracked: tracked, inventoryLevel: level } })
  end

  def json(body)
    { body: body.to_json, headers: HEADERS }
  end
end
