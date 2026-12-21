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

  test 'cost sync stays enabled by default and can be resumed' do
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
    assert_equal [[[@product.id], 'teste-local', 'tiny_2']] * 2, calls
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
