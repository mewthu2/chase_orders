require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'

class TinyCostImportTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  def setup
    @original = %w[TINY_02_COST_IMPORT_ENABLED TOKEN_TINY2_PRODUCTION].to_h { |key| [key, ENV[key]] }
    ENV['TOKEN_TINY2_PRODUCTION'] = 'teste-local'
    @product = Product.create!(sku: 'ABC-M', cost: '43.00')
  end

  def teardown
    @original.each { |key, value| ENV[key] = value }
  end

  test 'cost sync is off by default and requires explicit activation' do
    @product.update!(tiny_2_id: '123')
    calls = []
    Tiny::Products.stub(:update_cost_for_products, ->(products, token, kind) { calls << [products.pluck(:id), token, kind] }) do
      ENV.delete('TINY_02_COST_IMPORT_ENABLED')
      Tiny::Products.assert_cost
      ENV['TINY_02_COST_IMPORT_ENABLED'] = 'false'
      Tiny::Products.assert_cost
      ENV['TINY_02_COST_IMPORT_ENABLED'] = 'true'
      Tiny::Products.assert_cost
    end
    assert_equal [[[@product.id], 'teste-local', 'tiny_2']], calls
  end

  test 'a one-off lookup for an invoice cannot write back to the catalog when imports are off' do
    ENV['TINY_02_COST_IMPORT_ENABLED'] = 'false'
    @product.update!(cost: nil, tiny_2_id: '123')
    job = CreateNoteTinyJob.new
    job.stub(:fetch_cost_from_tiny, 30.5) do
      assert_equal 30.5, job.send(:resolve_cost, @product)
      assert_nil @product.reload.cost
    end
    @product.update!(cost: '43.00')
    job.stub(:fetch_cost_from_tiny, ->(*) { flunk 'custo local deve prevalecer' }) do
      assert_equal 43, job.send(:resolve_cost, @product)
    end
  end

  test 'pausing both import paths preserves Tiny IDs and the cost recorded in Honey' do
    ENV['TINY_02_COST_IMPORT_ENABLED'] = 'false'
    page = { 'numero_paginas' => 1, 'produtos' => [{ 'produto' => { 'codigo' => @product.sku, 'id' => '123' } }] }
    Tiny::Products.stub(:update_cost_for_products, ->(*) { flunk 'não importar custos durante a pausa' }) do
      Tiny::Products.stub(:get_products_response, page) do
        result = Tiny::Products.list_all_products('tiny_2', 'A', 'update_products_situation')
        assert_equal({ status: :success, processed_products: 1 }, result)
        Tiny::Products.assert_cost
      end
    end
    assert_equal '123', @product.reload.tiny_2_id.to_s
    assert_equal '43.00', @product.cost
  end
end
