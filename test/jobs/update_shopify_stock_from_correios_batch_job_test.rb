require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'

class UpdateShopifyStockFromCorreiosBatchJobTest < ActiveJob::TestCase
  self.fixture_table_names = []
  STOCK_URL = 'https://correios.example.com/itens/'.freeze

  FakeResponse = Struct.new(:body)

  # Shopify recusa o SKU "RECUSA" e aceita os demais.
  class FakeShopify
    def query(query:, variables:)
      item = variables[:input][:setQuantities].first[:inventoryItemId]
      errors = item.end_with?('/3') ? [{ 'field' => ['quantity'], 'message' => 'Inventory item not stocked' }] : []
      FakeResponse.new({ 'data' => { 'inventorySetOnHandQuantities' => { 'userErrors' => errors } } })
    end
  end

  def setup
    ENV['CORREIOS_ESTOQUE'] = STOCK_URL
    ENV['CHASE_ORDERS_TOKEN'] = 'shpat_test'
    ENV['LOCATION_LOG'] = '123'
    @ok = Product.create!(sku: 'SYNC-OK', shopify_inventory_item_id: '1', shopify_product_name: 'Legging OK')
    @missing = Product.create!(sku: 'SYNC-404', shopify_inventory_item_id: '2', shopify_product_name: 'Top Sumido')
    @refused = Product.create!(sku: 'SYNC-RECUSA', shopify_inventory_item_id: '3', shopify_product_name: 'Short Recusado')
    stub_request(:get, "#{STOCK_URL}SYNC-OK/estoque").to_return(status: 200, body: { disponivel: 7 }.to_json)
    stub_request(:get, "#{STOCK_URL}SYNC-404/estoque").to_return(status: 404, body: { mensagem: 'Item não encontrado' }.to_json)
    stub_request(:get, "#{STOCK_URL}SYNC-RECUSA/estoque").to_return(status: 200, body: { disponivel: 2 }.to_json)
    @attempt = Attempt.create!(kinds: :sync_correios_stock, status: :processing, params: { total: 3, total_batches: 1, processed_batches: 0, success: 0, failed: 0, errors: [], completed_batch_indexes: [] }.to_json)
  end

  test 'every failed product is recorded with where and why it failed' do
    ShopifyAPI::Clients::Graphql::Admin.stub(:new, FakeShopify.new) do
      UpdateShopifyStockFromCorreiosBatchJob.perform_now(@attempt.id, [@ok.id, @missing.id, @refused.id], 1, 1)
    end

    failures = @attempt.stock_sync_failures.order(:sku).to_a
    assert_equal %w[SYNC-404 SYNC-RECUSA], failures.map(&:sku)
    assert_equal 'correios', failures.first.stage
    assert_match(/404.*Item não encontrado/, failures.first.reason)
    assert_equal 'shopify', failures.last.stage
    assert_match(/not stocked/, failures.last.reason)

    summary = JSON.parse(@attempt.reload.params)
    assert_equal [1, 2], [summary['success'], summary['failed']]
  end
end

# Melhoria #3: produto apagado da Shopify sai das próximas sincronizações; recadastrado ganha o vínculo novo.
class UpdateShopifyStockMissingItemTest < ActiveJob::TestCase
  self.fixture_table_names = []
  STOCK_URL = 'https://correios.example.com/itens/'.freeze
  FakeResponse = Struct.new(:body)

  # Item 10 foi apagado (SKU some da Shopify); item 20 foi recadastrado como 21; 21 aceita a gravação.
  class FakeShopify
    attr_reader :set_items

    def initialize = @set_items = []

    def query(query:, variables:)
      if query.include?('productVariants')
        nodes = variables[:q].include?('SYNC-RECAD') ? [{ 'id' => 'gid://shopify/ProductVariant/77', 'sku' => 'SYNC-RECAD', 'inventoryItem' => { 'id' => 'gid://shopify/InventoryItem/21' }, 'product' => { 'id' => 'gid://shopify/Product/5' } }] : []
        return FakeResponse.new({ 'data' => { 'productVariants' => { 'nodes' => nodes } } })
      end

      item = variables[:input][:setQuantities].first[:inventoryItemId]
      @set_items << item
      errors = item.end_with?('/21') ? [] : [{ 'field' => %w[input setQuantities 0 inventoryItemId], 'message' => 'The specified inventory item could not be found.' }]
      FakeResponse.new({ 'data' => { 'inventorySetOnHandQuantities' => { 'userErrors' => errors } } })
    end
  end

  def setup
    ENV['CORREIOS_ESTOQUE'] = STOCK_URL
    ENV['CHASE_ORDERS_TOKEN'] = 'shpat_test'
    ENV['LOCATION_LOG'] = '123'
    @gone = Product.create!(sku: 'SYNC-GONE', shopify_inventory_item_id: '10', shopify_variant_id: '100', shopify_product_name: 'Baby Look Grey Lead')
    @recad = Product.create!(sku: 'SYNC-RECAD', shopify_inventory_item_id: '20', shopify_product_name: 'Top Recadastrado')
    [@gone, @recad].each { |p| stub_request(:get, "#{STOCK_URL}#{p.sku}/estoque").to_return(status: 200, body: { disponivel: 4 }.to_json) }
    @attempt = Attempt.create!(kinds: :sync_correios_stock, status: :processing, params: { total: 2, total_batches: 1, processed_batches: 0, success: 0, failed: 0, errors: [], completed_batch_indexes: [] }.to_json)
  end

  test 'a product deleted from Shopify leaves the sync and a re-registered one is relinked and updated' do
    shopify = FakeShopify.new
    ShopifyAPI::Clients::Graphql::Admin.stub(:new, shopify) do
      UpdateShopifyStockFromCorreiosBatchJob.perform_now(@attempt.id, [@gone.id, @recad.id], 1, 1)
    end

    assert_nil @gone.reload.shopify_inventory_item_id
    assert_equal '21', @recad.reload.shopify_inventory_item_id
    assert_equal '77', @recad.shopify_variant_id
    assert_includes shopify.set_items, 'gid://shopify/InventoryItem/21'

    failure = @attempt.stock_sync_failures.sole
    assert_equal ['SYNC-GONE', 'removido'], [failure.sku, failure.stage]
    summary = JSON.parse(@attempt.reload.params)
    assert_equal [1, 0, 1], [summary['success'], summary['failed'], summary['removed']]
    assert_match(/1 não existem mais na Shopify/, @attempt.message)
  end
end
