# frozen_string_literal: true

module ProductCatalog
  PAGE_SIZE = 50
  SHARED = %w[shopify_product_name vendor tags].freeze
  OPTIONS = %w[option1 option2 option3].freeze
  MONEY = %w[price compare_at_price cost].freeze
  VARIANT = (['sku'] + MONEY + OPTIONS).freeze
  FISCAL = %w[ncm cest origin commercial_unit].freeze
  EDITABLE = (SHARED + VARIANT + FISCAL).freeze
  LINKS = %w[shopify_product_id shopify_variant_id shopify_inventory_item_id].freeze

  LABELS = {
    'sku' => 'SKU', 'shopify_product_name' => 'Produto', 'option1' => 'Opção 1',
    'option2' => 'Opção 2', 'option3' => 'Opção 3', 'price' => 'Preço',
    'compare_at_price' => 'Preço de comparação', 'cost' => 'Custo', 'vendor' => 'Fornecedor',
    'tags' => 'Tags', 'ncm' => 'NCM', 'cest' => 'CEST', 'origin' => 'Origem',
    'commercial_unit' => 'Unidade', 'image_url' => 'URL da imagem',
    'shopify_product_id' => 'Produto Shopify', 'shopify_variant_id' => 'Variante Shopify',
    'shopify_inventory_item_id' => 'Item de estoque Shopify',
    'tiny_lagoa_seca_product_id' => 'Tiny Lagoa Seca', 'tiny_bh_shopping_id' => 'Tiny BH Shopping',
    'tiny_rj_id' => 'Tiny RJ', 'tiny_2_id' => 'Tiny 2', 'stock_tiny_2' => 'Estoque Tiny 2',
    'id' => 'ID Honey', 'created_at' => 'Cadastro', 'updated_at' => 'Atualização'
  }.freeze

  def self.columns(user)
    locations = user.available_locations_for_user.to_h { |name, key| ["stock_#{key}", name] }
    LABELS.merge(locations)
  end

  # Movimentações de estoque não invalidam a edição do cadastro.
  def self.revision(product)
    Digest::SHA256.hexdigest(product.attributes.values_at('id', *LINKS, *EDITABLE).to_json)
  end

  class Invalid < StandardError; end
end
