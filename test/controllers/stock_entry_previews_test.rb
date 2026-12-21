require 'test_helper'
require 'webmock/minitest'
require_relative '../support/finance_factory'

class StockEntryPreviewsTest < ActionDispatch::IntegrationTest
  include FinanceFactory
  self.fixture_table_names = []

  def setup
    Profile.find_or_create_by!(id: Profile::USER) { |profile| profile.name = 'Usuário' }
    @operator = finance_user
    @profile = Profile.create!(name: 'Vínculos de entrada')
    @profile.update!(screen_actions: { stock_entries: 'VE' })
    @operator.profiles << @profile
    sign_in @operator
    @company = Company.create!(cnpj: '11222333000181', legal_name: 'Loja teste', tax_regime: 1, street: 'Rua A', number: '1',
                               neighbourhood: 'Centro', city: 'BH', city_ibge_code: '3106200', state: 'MG', zip: '30000000')
    @product = Product.create!(sku: 'AZ-M', shopify_product_name: 'Legging azul', option1: 'M', cost: '35.00', price: '109.90')
    @small = Product.create!(sku: 'AZ-P', shopify_product_name: 'Legging azul', option1: 'P', cost: '30', ncm: '61091000')
    @entry = purchase(101)
  end

  def purchase(number, supplier: '45723174000110', day: 1, env: 1, code: 'FORN-1', protocol: nil)
    key = format('%044d', number)
    lines = [[10, 40], [30, 44]].map.with_index(1) do |(quantity, price), i|
      <<~XML
        <det nItem="#{i}"><prod><cProd>#{code}</cProd><cEAN>SEM GTIN</cEAN><xProd>Calça #{i}</xProd>
        <NCM>61062000</NCM><CFOP>6101</CFOP><uCom>PC</uCom><qCom>#{quantity}</qCom>
        <vUnCom>#{price}</vUnCom><vProd>#{quantity * price}</vProd></prod></det>
      XML
    end.join
    xml = <<~XML
      <nfeProc xmlns="http://www.portalfiscal.inf.br/nfe"><NFe><infNFe Id="NFe#{key}">
      <ide><nNF>#{number}</nNF><serie>1</serie><tpAmb>#{env}</tpAmb><finNFe>1</finNFe>
      <dhEmi>2026-12-0#{day}T10:00:00-03:00</dhEmi></ide>
      <emit><CNPJ>#{supplier}</CNPJ><xNome>Fornecedor teste</xNome></emit><dest><CNPJ>#{@company.cnpj}</CNPJ></dest>
      #{lines}</infNFe></NFe><protNFe><infProt><tpAmb>1</tpAmb><nProt>123000000000001</nProt><cStat>100</cStat><chNFe>#{protocol || key}</chNFe></infProt></protNFe></nfeProc>
    XML
    StockEntries::XmlImport.call(xml, user: @operator)
  end

  def choose(item, product = @product, remember: false)
    patch item_stock_entry_catalog_preview_path(item.stock_entry_id, item_id: item.id),
          params: { product_id: product.id, remember: remember ? '1' : '0', version: item.reload.catalog_link&.cache_key_with_version }
  end

  def review(entry)
    get stock_entry_catalog_preview_path(entry)
    token = css_select('input[name=revision]').first&.[]('value')
    post stock_entry_catalog_preview_path(entry), params: { revision: token, purchase: '1' }
  end

  test 'operator searches by variant and reviews weighted cost without changing the catalog or invoice' do
    original = [@product.reload.attributes, @small.reload.attributes, @entry.reload.attributes, @entry.xml.download, @entry.quantities]
    get stock_entry_path(@entry)
    assert_select "a[href='#{stock_entry_catalog_preview_path(@entry)}']"
    get stock_entry_catalog_preview_path(@entry, item_id: @entry.items.first.id, q: 'Legging AZ-M')
    assert_response :success
    assert_select 'input[name=product_id]', count: 1
    assert_select "input[value='#{@product.id}'][name=product_id]"
    assert_no_difference ['FiscalNote.count', 'StockPlacement.count', 'Product.count', 'ProductUpdate.count'] do
      @entry.items.each { |item| choose(item) }
      review(@entry)
      follow_redirect!
      assert_select '#previa', text: /R\$ 43,00/
      assert_select '#previa', text: /Preencher 61062000/
      assert_select '#previa', text: /Revisada na simulação/
      review(@entry)
      assert_equal 1, StockEntrySimulation.where(stock_entry: @entry).count
    end
    assert_equal original, [@product.reload.attributes, @small.reload.attributes, @entry.reload.attributes, @entry.xml.download, @entry.quantities]
  end

  test 'a remembered code is only suggested to the same supplier, never auto-selected' do
    choose(@entry.items.first, remember: true)
    same = purchase(102)
    other = purchase(103, supplier: '11444777000161')
    get stock_entry_catalog_preview_path(same, item_id: same.items.first.id)
    assert_select 'input[name=product_id]', count: 1
    assert_select 'input[name=product_id][checked]', count: 0
    assert_empty StockEntryItemLink.for_entry(same)
    get stock_entry_catalog_preview_path(other, item_id: other.items.first.id)
    assert_select 'input[name=product_id]', count: 0
    choose(@entry.items.last, @small, remember: true)
    get stock_entry_catalog_preview_path(same, item_id: same.items.first.id)
    assert_select 'input[name=product_id]', count: 2
    assert_includes response.body, 'Conflito entre variantes'
  end

  test 'exact matches are suggestions and duplicated catalog SKUs demand an explicit selection' do
    entry = purchase(102, code: @product.sku)
    assert_equal 'SKU exato', StockEntries::ProductMatcher.new(entry).suggestions[@product.sku][:source]
    Product.create!(sku: @product.sku, option1: 'Outro')
    assert_equal 2, StockEntries::ProductMatcher.new(entry).suggestions[@product.sku][:products].size
    assert_empty StockEntryItemLink.for_entry(entry)
  end

  test 'different sizes stay separate and an existing NCM is never replaced' do
    choose(@entry.items.first)
    choose(@entry.items.last, @small)
    rows = StockEntries::CatalogPreview.new(@entry.reload).rows
    assert_equal [40, 44], rows.pluck(:price)
    assert_match(/Manter cadastro/, rows.last[:ncm])
    assert_equal '61091000', @small.reload.ncm
    choose(@entry.items.last)
    @entry.items.last.update!(ncm: '61091000')
    assert_match(/divergentes/, StockEntries::CatalogPreview.new(@entry.reload).rows.first[:ncm])
  end

  test 'an older XML cannot take precedence over a newer reviewed purchase and unlink reopens review' do
    newer = purchase(102, day: 3)
    newer.items.first.update!(unit_price: 48, total: 480)
    newer.items.each { |item| choose(item) }
    review(newer)
    @entry.items.each { |item| choose(item) }
    review(@entry)
    follow_redirect!
    assert_select '#previa', text: /Prevalece a mais recente · NF-e 102/
    assert_select '#previa', text: /Custo simulado R\$ 45,00/
    item = newer.items.first
    delete item_stock_entry_catalog_preview_path(newer, item_id: item.id), params: { version: item.reload.catalog_link.cache_key_with_version }
    assert_nil newer.reload.simulation
    assert_nil item.reload.catalog_link
    assert_nil StockEntries::CatalogPreview.new(@entry.reload).rows.first[:newer]
  end

  test 'equal issue times are flagged, and removing a simulated invoice cleans only its links and review' do
    other = purchase(102)
    [@entry, other].each do |entry|
      entry.items.each { |item| choose(item) }
      review(entry)
    end
    assert StockEntries::CatalogPreview.new(@entry.reload).rows.first[:newer][:tie]
    assert_difference({ 'StockEntryItemLink.count' => -2, 'StockEntrySimulation.count' => -1 }) { other.reload.destroy! }
    assert @entry.reload.simulation
    assert_equal '35.00', @product.reload.cost
  end

  test 'a concurrent change invalidates a review and zero NCM remains pending' do
    @entry.items.update_all(ncm: '00000000')
    @entry.items.each { |item| choose(item) }
    get stock_entry_catalog_preview_path(@entry)
    assert_select '#previa', text: /Revisar NCM ausente ou inválido/
    token = css_select('input[name=revision]').first['value']
    choose(@entry.items.last, @small)
    post stock_entry_catalog_preview_path(@entry), params: { revision: token, purchase: '1' }
    assert_match(/mudaram/, flash[:alert])
    assert_nil @entry.reload.simulation
  end

  test 'missing links, wrong protocol, test XML, incompatible units and invalid prices cannot enter simulated history' do
    review(@entry)
    assert_match(/pendentes/, flash[:alert])
    [purchase(102, env: 2), purchase(103, protocol: '2' * 44)].each do |entry|
      entry.items.each { |item| choose(item) }
      review(entry)
      assert_match(/protocolo/, flash[:alert])
    end
    @entry.items.each { |item| choose(item) }
    [{ unit: 'CX' }, { unit: 'PC', quantity: 0 }, { quantity: 10, unit_price: 0 }, { unit_price: 40, total: 7 }].each do |attrs|
      @entry.items.first.update!(attrs)
      assert_nil StockEntries::CatalogPreview.new(@entry.reload).rows.first[:price]
      review(@entry)
    end
    assert_equal 0, StockEntrySimulation.count
  end

  test 'ignoring a line requires a reason, stale changes are rejected and an entry cannot edit another one' do
    item = @entry.items.first
    path = item_stock_entry_catalog_preview_path(@entry, item_id: item.id)
    patch path, params: { outside: 1, reason: ' ' }
    assert_nil item.reload.catalog_link
    patch path, params: { outside: 1, reason: 'Material de consumo' }
    assert_equal 'Material de consumo', item.reload.catalog_link.ignored_reason
    patch path, params: { product_id: @product.id }
    assert_match(/outra aba/, flash[:alert])
    assert_nil item.reload.catalog_link.product_id
    other = purchase(102)
    patch item_stock_entry_catalog_preview_path(@entry, item_id: other.items.first.id), params: { product_id: @product.id }
    assert_response :not_found
    assert_empty StockEntryItemLink.for_entry(other)
  end

  test 'view and import rights alone cannot open, change or review links' do
    @profile.update!(screen_actions: { stock_entries: 'VC' })
    get stock_entry_path(@entry)
    assert_select "a[href='#{stock_entry_catalog_preview_path(@entry)}']", count: 0
    get stock_entry_catalog_preview_path(@entry)
    assert_redirected_to root_path
    choose(@entry.items.first)
    assert_redirected_to root_path
    post stock_entry_catalog_preview_path(@entry), params: { purchase: '1' }
    assert_redirected_to root_path
    assert_equal 0, StockEntryItemLink.count
  end
end
