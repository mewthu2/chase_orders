require 'test_helper'
require 'webmock/minitest'

class ProductCatalogControllerTest < ActionDispatch::IntegrationTest
  self.fixture_table_names = []
  URL = ProductCatalog::ShopifyGateway::URL

  setup do
    Profile.find_or_create_by!(id: Profile::USER) { |p| p.name = 'Usuário' }
    @user = User.create!(name: 'Catálogo', email: 'catalog@example.org', password: 'password123')
    @profile = Profile.create!(name: 'Revisão', allowed_locations: ['rj'], screen_actions: { product_catalog: 'VE' })
    @user.profiles << @profile
    sign_in @user
    @old_token = ENV['CHASE_ORDERS_TOKEN']
    ENV['CHASE_ORDERS_TOKEN'] = 'catalog-test'
    @item = product('AZ-P', 12, 'P')
    @other = product('AZ-M', 13, 'M')
  end

  teardown { ENV['CHASE_ORDERS_TOKEN'] = @old_token }

  def product(sku, id, size)
    Product.create!(sku: sku, shopify_product_id: '10', shopify_variant_id: id.to_s, shopify_inventory_item_id: (id + 10).to_s,
                    shopify_product_name: 'Regata', vendor: 'Marca', tags: 'Sol, Malha', option1: size,
                    cost: '39.50', price: '110.00', ncm: '61099000', stock_rj: 3, stock_bh_shopping: '9',
                    image_url: 'https://cdn.shopify.com/image.jpg')
  end

  def change(item, fields)
    { id: item.id, revision: ProductCatalog.revision(item), changes: fields }
  end

  def save(*changes)
    patch product_catalog_path, params: { rows: changes }, as: :json
  end

  def node(item)
    { id: "gid://shopify/ProductVariant/#{item.shopify_variant_id}", sku: item.sku, price: '110.0', compareAtPrice: nil,
      selectedOptions: [{ name: 'Tamanho', value: item.option1 }],
      product: { id: 'gid://shopify/Product/10', title: item.shopify_product_name, vendor: item.vendor, tags: %w[Malha Sol] },
      inventoryItem: { id: "gid://shopify/InventoryItem/#{item.shopify_inventory_item_id}", unitCost: { amount: '39.5' } } }
  end

  def shopify(operation, data)
    stub = stub_request(:post, URL).with(headers: { 'X-Shopify-Access-Token' => 'catalog-test' }) do |request|
      JSON.parse(request.body)['query'].include?("#{operation}(")
    end
    stub.to_return(status: 200, body: { data: data }.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  test 'missing Honey token blocks Shopify edits without affecting local fiscal updates' do
    ENV.delete('CHASE_ORDERS_TOKEN')
    save change(@item, price: '130')
    assert_response :bad_gateway
    assert_includes response.parsed_body['error'], 'não está configurada'
    assert_equal '110.00', @item.reload.price
    assert_equal 0, ProductUpdate.count

    save change(@item, origin: '2')
    assert_response :success
    assert_equal 2, @item.reload.origin
    assert_not_requested :post, URL
  end

  test 'placement, accessible variants, reserved columns and scoped stock' do
    areas = Navigation.menu.pluck(:id)
    assert_equal 'produtos', areas[areas.index('loja') + 1]
    get product_catalog_path
    assert_response :success
    assert_select '.sb-section[data-area="produtos"] .sb-link.is-active'
    assert_select '#product-catalog tbody tr', count: 2
    assert_select 'th[data-key="stock_rj"]'
    assert_select 'th[data-key="stock_bh_shopping"]', count: 0
    assert_select 'input[data-field="stock_rj"]', count: 0
    assert_select 'input[data-field="price"]', count: 2
    assert_select '.pc-alert', count: 0
    admin = Profile.find_or_create_by!(id: Profile::ADMIN) { |p| p.name = 'Admin' }
    @user.profiles << admin
    assert_equal Product.column_names.sort, ProductCatalog.columns(@user.reload).keys.sort
  end

  test 'profile with view only cannot edit even with a crafted request or format' do
    @profile.update!(screen_actions: { product_catalog: 'V' })
    get product_catalog_path
    assert_response :success
    assert_select '#pc-save, .pc-input', count: 0
    save change(@item, price: '50')
    assert_response :forbidden
    patch product_catalog_path(format: :csv), params: { rows: [change(@item, ncm: '99999999')] }
    assert_response :forbidden
    assert_equal '61099000', @item.reload.ncm
    assert_not_requested :post, URL
  end

  test 'no screen access hides the menu and blocks direct access' do
    @profile.update!(screen_actions: {})
    refute_includes Navigation.for(@user.reload).pluck(:id), 'produtos'
    get product_catalog_path
    assert_redirected_to root_path
    save change(@item, ncm: '99999999')
    assert_response :forbidden
  end

  test 'filters before paginating and retains blank and duplicate SKUs' do
    Product.create!(sku: nil)
    Product.create!(sku: ' az-p ', shopify_product_name: 'Duplicado')
    Product.create!(sku: 'C', price: '100', compare_at_price: '80')
    get product_catalog_path, params: { issue: 'duplicate', q: 'Regata' }
    assert_select '#product-catalog tbody tr', count: 1
    assert_select '.pc-alert[title*="duplicado"]'
    get product_catalog_path, params: { issue: 'sku' }
    assert_select '#product-catalog tbody tr', count: 1
    get product_catalog_path, params: { issue: 'compare_at_price' }
    assert_select '#product-catalog tbody tr', count: 1
    get product_catalog_path, params: { issue: 'pending' }
    assert_select '#product-catalog tbody tr', count: 4
    get product_catalog_path, params: { q: '%' }
    assert_select '.pc-empty'
    51.times { |i| Product.create!(sku: "TEST-#{i}") }
    get product_catalog_path, params: { issue: 'ncm', q: 'TEST-', page: '2' }
    assert_select '#product-catalog tbody tr', count: 1
  end

  test 'fiscal updates are local, validated and audited' do
    save change(@item, ncm: '61091000', commercial_unit: 'pc'), change(@other, origin: '2')
    assert_response :success
    assert_equal '61091000', @item.reload.ncm
    assert_equal 'PC', @item.commercial_unit
    assert_equal 2, @other.reload.origin
    assert_equal 3, ProductUpdate.where(user: @user, kinds: :success).count
    assert_not_requested :post, URL
  end

  test 'rejects protected fields, malformed data and stale versions' do
    [{ id: '1' }, { stock_rj: '5' }, { shopify_variant_id: '1' }, { sku: '' }, { price: '-10' },
     { price: '12,001' }, { origin: 'a' }, { ncm: '123' }, { option2: 'Nova' }, { price: ['20'] }].each do |fields|
      save change(@item, fields)
      assert_response :unprocessable_entity
    end
    stale = change(@item, price: '123')
    @item.update!(price: '120')
    save stale
    assert_response :unprocessable_entity
    assert_not_requested :post, URL
    assert_equal '120', @item.reload.price
    assert_equal 0, ProductUpdate.count
  end

  test 'edits two variants in one mutation using verified ids and only changed fields' do
    shopify('CatalogVariants', nodes: [node(@item), node(@other)])
    shopify('CatalogUpdate', productVariantsBulkUpdate: { userErrors: [], productVariants: [
              node(@item).merge(price: '125.90', selectedOptions: [{ name: 'Tamanho', value: 'G' }]),
              node(@other).merge(inventoryItem: { unitCost: { amount: '42.0' } })
            ] })
    save change(@item, price: '125,90', option1: 'G'), change(@other, cost: '42')
    assert_response :success
    assert_requested(:post, URL, times: 1) do |r|
      variables = JSON.parse(r.body)['variables']
      variables['variants'] == [
        { 'id' => node(@item)[:id], 'price' => '125.90', 'optionValues' => [{ 'optionName' => 'Tamanho', 'name' => 'G' }] },
        { 'id' => node(@other)[:id], 'inventoryItem' => { 'cost' => '42' } }
      ]
    end
    assert_equal '125.90', @item.reload.price
    assert_equal 'G', @item.option1
    assert_equal '42.0', @other.reload.cost
    assert_equal ProductCatalog.revision(@other), response.parsed_body.dig('saved', @other.id.to_s, 'revision')
  end

  test 'shared fields affect all variants and only confirmed fields persist after partial failure' do
    shopify('CatalogVariants', nodes: [node(@item)])
    shopify('CatalogProduct', productUpdate: { product: node(@item)[:product].merge(title: 'Regata nova'), userErrors: [] })
    shopify('CatalogUpdate', productVariantsBulkUpdate: { userErrors: [{ message: 'Preço recusado' }] })
    save change(@item, shopify_product_name: 'Regata nova', price: '100', origin: '2')
    assert_response :success
    assert_includes response.parsed_body['error'], 'Preço recusado'
    assert_equal 'Regata nova', @other.reload.shopify_product_name
    assert_equal 'Regata nova', @item.reload.shopify_product_name
    assert_equal '110.00', @item.price
    assert_equal 0, @item.origin
    assert_equal 2, ProductUpdate.count
  end

  test 'disagreed shared values, absent links and other products cannot share one mutation' do
    save change(@item, vendor: 'A'), change(@other, vendor: 'B')
    assert_response :unprocessable_entity
    @other.update!(shopify_product_id: '99')
    save change(@item, vendor: 'A'), change(@other, vendor: 'A')
    assert_response :unprocessable_entity
    @item.update!(shopify_variant_id: nil)
    save change(@item, price: '12')
    assert_response :unprocessable_entity
    assert_not_requested :post, URL
  end

  test 'mismatched SKU and newer Shopify values block writes' do
    [node(@item).merge(sku: 'OUTRO'), node(@item).merge(price: '135.00')].each do |remote|
      shopify('CatalogVariants', nodes: [remote])
      save change(@item, price: '130')
      assert_response :unprocessable_entity
      assert_equal '110.00', @item.reload.price
    end
    assert_requested :post, URL, times: 2
  end

  test 'no local changes when Shopify rejects a mutation or times out' do
    shopify('CatalogVariants', nodes: [node(@item)])
    shopify('CatalogUpdate', productVariantsBulkUpdate: { userErrors: [{ message: 'Recusado' }] })
    save change(@item, price: '130')
    assert_response :bad_gateway
    stub_request(:post, URL).to_timeout
    save change(@item, price: '130')
    assert_response :bad_gateway
    assert_equal '110.00', @item.reload.price
    assert_equal 0, ProductUpdate.count
  end

  test 'JSON edits require a session authenticity token when forgery protection is active' do
    previous = ProductCatalogController.allow_forgery_protection
    ProductCatalogController.allow_forgery_protection = true
    save change(@item, origin: '2')
    assert_response :unprocessable_entity
    assert_equal 0, @item.reload.origin
    sign_in @user
    get product_catalog_path
    assert_response :success
    token = css_select('meta[name="csrf-token"]').first['content']
    patch product_catalog_path, params: { rows: [change(@item, origin: '2')] }, as: :json,
          headers: { 'X-CSRF-Token' => token }
    assert_response :success
    assert_equal 2, @item.reload.origin
  ensure
    ProductCatalogController.allow_forgery_protection = previous
  end

  test 'malformed or contradictory Shopify confirmation does not become the local value' do
    shopify('CatalogVariants', nodes: [node(@item)])
    shopify('CatalogUpdate', productVariantsBulkUpdate: { userErrors: [], productVariants: [node(@item)] })
    save change(@item, price: '130')
    assert_response :bad_gateway
    assert_equal 0, ProductUpdate.count
    shopify('CatalogProduct', productUpdate: { userErrors: [], product: { id: node(@item)[:product][:id] } })
    save change(@item, vendor: 'Nova marca')
    assert_response :bad_gateway
    assert_equal 'Marca', @item.reload.vendor
  end

  test 'an invalid fiscal field aborts the group before any Shopify mutation' do
    shopify('CatalogVariants', nodes: [node(@item)])
    save change(@item, price: '130'), change(@other, ncm: '100')
    assert_response :unprocessable_entity
    assert_requested :post, URL, times: 1
    assert_equal 0, ProductUpdate.count
  end

  test 'SKU is tied to the verified inventory item, and cannot collide with an existing code' do
    shopify('CatalogVariants', nodes: [node(@item)])
    save change(@item, sku: 'az-m')
    assert_response :unprocessable_entity
    assert_equal 'AZ-P', @item.reload.sku

    shopify('CatalogUpdate', productVariantsBulkUpdate: { userErrors: [], productVariants: [node(@item).merge(sku: 'NOVO-P')] })
    save change(@item, sku: 'NOVO-P')
    assert_response :success
    assert_requested(:post, URL, times: 1) do |request|
      JSON.parse(request.body).dig('variables', 'variants', 0, 'inventoryItem') == { 'sku' => 'NOVO-P' }
    end
    assert_equal 'NOVO-P', @item.reload.sku
    assert_equal 'AZ-P', ProductUpdate.last.original_value
  end

  test 'tag updates send individual strings and update siblings outside the submitted rows' do
    shopify('CatalogVariants', nodes: [node(@item)])
    shopify('CatalogProduct', productUpdate: { product: node(@item)[:product].merge(tags: %w[Nova Sol]), userErrors: [] })
    save change(@item, tags: 'Sol, Nova')
    assert_response :success
    assert_requested(:post, URL, times: 1) do |request|
      JSON.parse(request.body).dig('variables', 'product') == { 'id' => 'gid://shopify/Product/10', 'tags' => %w[Sol Nova] }
    end
    assert_equal 'Nova, Sol', @other.reload.tags
    assert_equal 2, ProductUpdate.count
  end
end
