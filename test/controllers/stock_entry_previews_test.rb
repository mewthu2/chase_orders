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
    codes = code.is_a?(Array) ? code : [code, code]
    lines = codes.map.with_index(1) do |raw_code, i|
      quantity, price = i == 1 ? [10, 40] : [30, 44]
      <<~XML
        <det nItem="#{i}"><prod><cProd>#{ERB::Util.html_escape(raw_code)}</cProd><cEAN>SEM GTIN</cEAN><xProd>Calça #{i}</xProd>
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

  def preview_revision(entry)
    get stock_entry_catalog_preview_path(entry)
    assert_response :success
    css_select('input[name=revision]').first&.[]('value')
  end

  def review(entry, token: preview_revision(entry))
    post confirm_stock_entry_catalog_preview_path(entry), params: { revision: token, confirm_purchase: '1' }
  end

  test 'only a separate confirmation updates the weighted cost and missing NCM and saves an immutable receipt' do
    @entry.items.each { |line| choose(line) }
    before = [@entry.reload.attributes, @entry.xml.download, @entry.quantities, @product.price]
    token = preview_revision(@entry)
    assert token.present?
    assert_equal ['35.00', nil], @product.reload.values_at(:cost, :ncm)
    assert_no_difference ['StockPlacement.count', 'FiscalNote.count', 'ProductUpdate.count'] do
      assert_difference({ 'StockEntryConfirmation.count' => 1, 'StockEntryProductChange.count' => 1 }) do
        post confirm_stock_entry_catalog_preview_path(@entry),
             params: { confirm_purchase: '1', revision: token, cost: '1', ncm: '11111111', user_id: 999, product_id: @small.id }
      end
      follow_redirect!
      assert_select '#previa', text: /R\$ 43,00/
      assert_select 'input[name=confirm_purchase]', count: 0
      assert_select 'input[name=product_id]', count: 0
    end
    receipt = @entry.reload.confirmation
    assert_equal @operator.id, receipt.user_id
    assert_equal [43, '61062000'], [@product.reload.cost.to_d, @product.ncm]
    change = receipt.product_changes.sole
    assert_equal [@product.id, @product.sku, 40, 43], change.values_at(:product_id, :sku, :quantity, :invoice_cost)
    assert_equal ['35.00', @product.cost, nil, '61062000'], change.values_at(:previous_cost, :resulting_cost, :previous_ncm, :resulting_ncm)
    assert_equal before, [@entry.attributes, @entry.xml.download, @entry.quantities, @product.price]
    @product.update!(cost: '99.50')
    assert_no_difference ['StockEntryConfirmation.count', 'StockEntryProductChange.count'] do
      review(@entry, token:)
      follow_redirect!
      assert_select '#previa', text: /R\$ 43,00/
    end
    assert_equal '99.50', @product.reload.cost
    @profile.update!(screen_actions: { stock_entries: 'VED' })
    assert_no_difference('StockEntry.count') { delete stock_entry_path(@entry) }
    assert_match(/já foi confirmada/, flash[:alert])
    get stock_entry_path(@entry)
    assert_select "a[href='#{stock_entry_catalog_preview_path(@entry)}']", text: /histórico/
  end

  test 'a newer purchase updates cost without overwriting an existing NCM, excluded lines stay excluded' do
    choose(@entry.items.first, @small)
    patch item_stock_entry_catalog_preview_path(@entry, item_id: @entry.items.last.id), params: { outside: 1, reason: 'Uso interno' }
    review(@entry)
    assert_equal [40, '61091000'], [@small.reload.cost.to_d, @small.ncm]
    assert_equal 1, @entry.reload.confirmation.product_changes.count
    latest = purchase(102, day: 4)
    latest.items.each { |line| choose(line, @small) }
    review(latest)
    assert_equal [43, '61091000'], [@small.reload.cost.to_d, @small.ncm]
    assert_equal 40, latest.reload.confirmation.product_changes.sole.previous_cost.to_d
  end

  test 'a newer purchase with unchanged cost still takes precedence and invalid NCM is not copied' do
    @product.update!(cost: '43.00')
    newer = purchase(102, day: 4)
    newer.items.update_all(ncm: '00000000')
    newer.items.each { |line| choose(line) }
    review(newer)
    assert_equal ['43.00', nil], @product.reload.values_at(:cost, :ncm)
    @entry.items.first.update!(unit_price: 80, total: 800)
    @entry.items.each { |line| choose(line) }
    review(@entry)
    assert_equal ['43.00', '61062000'], @product.reload.values_at(:cost, :ncm)
    assert_equal newer.id, @entry.reload.confirmation.product_changes.sole.newer_entry_id
  end

  test 'conflicting NCMs leave the field blank and do not block the valid cost' do
    @entry.items.last.update!(ncm: '61090000')
    @entry.items.each { |line| choose(line) }
    review(@entry)
    assert_equal 43, @product.reload.cost.to_d
    assert_nil @product.ncm
    assert_match(/divergentes/, @entry.reload.confirmation.product_changes.sole.ncm_note)
  end

  test 'a stale catalog change, missing token or changed SKU blocks all writes' do
    entry = purchase(102, code: @product.sku)
    post match_exact_stock_entry_catalog_preview_path(entry)
    token = preview_revision(entry)
    @product.update_columns(cost: '90')
    review(entry, token:)
    assert_match(/mudaram/, flash[:alert])
    review(entry, token: nil)
    assert_nil entry.reload.confirmation
    @product.update_columns(sku: 'NOVO')
    review(entry)
    assert_match(/SKU/, flash[:alert])
    assert_nil entry.reload.confirmation
    assert_equal ['90', nil], @product.reload.values_at(:cost, :ncm)
  end

  test 'one invalid product rolls back the entire invoice and history' do
    choose(@entry.items.first)
    choose(@entry.items.last, @small)
    @small.update_columns(origin: 99)
    assert_no_difference ['StockEntryConfirmation.count', 'StockEntryProductChange.count'] do
      review(@entry)
    end
    assert_match(/Nenhum produto foi alterado/, flash[:alert])
    assert_equal ['35.00', nil], @product.reload.values_at(:cost, :ncm)
    assert_equal '30', @small.reload.cost
  end

  test 'the confirmation endpoint rechecks edit permission after preview' do
    @entry.items.each { |line| choose(line) }
    token = preview_revision(@entry)
    @profile.update!(screen_actions: { stock_entries: 'VC' })
    review(@entry, token:)
    assert_redirected_to root_path
    assert_nil @entry.reload.confirmation
    assert_equal ['35.00', nil], @product.reload.values_at(:cost, :ncm)
  end

  test 'opening the matcher links only literal unique XML codes even with a case insensitive database' do
    Product.create!(sku: '0012')
    Product.create!(sku: 'aZ-P')
    Product.create!(sku: 'ABC ')
    Product.create!(sku: 'café')
    entry = purchase(102, code: ['az-m', ' AZ-M', 'AZ-M ', 'AZM', '12', 'A', 'ABC', 'cafe', '', 'AZ-P', 'aZ-P', '0012'])
    assert_equal ['AZ-M'] * 3, entry.items.first(3).map(&:sku)
    post match_exact_stock_entry_catalog_preview_path(entry), params: { product_id: @product.id }
    assert_response :see_other
    assert_redirected_to stock_entry_catalog_preview_path(entry)
    assert_equal [nil] * 9 + ['AZ-P', 'aZ-P', '0012'], entry.reload.items.map { |i| i.catalog_link&.product&.sku }
    follow_redirect!
    assert_select 'tr', text: /Automático · SKU idêntico/, count: 3
    assert_select 'tr', text: /Pendente/, count: 9
    assert_select 'tr', text: /az-m.*SKU exato/m, count: 0
    choose(entry.items.first)
    assert entry.items.first.reload.catalog_link.manual?
  end

  test '27 different exact codes with one existing decision create only 26 links, once' do
    products = Array.new(27) { |i| Product.create!(sku: format('TEST-%04d', i), cost: '35.00') }
    entry = purchase(2229, code: products.map(&:sku))
    choose(entry.items.first, products.first, remember: true)
    previous = entry.items.first.reload.catalog_link.attributes
    original = [entry.reload.attributes, entry.xml.download, products.map { |p| p.reload.attributes }]
    path = match_exact_stock_entry_catalog_preview_path(entry)
    assert_no_difference ['StockEntrySimulation.count', 'ProductUpdate.count', 'FiscalNote.count', 'StockPlacement.count'] do
      assert_difference('StockEntryItemLink.count', 26) { post path }
      assert_match(/26 itens vinculados/, flash[:notice])
      follow_redirect!
      assert_select '#previa tbody tr', count: 27
      assert_no_difference('StockEntryItemLink.count') { post path }
    end
    links = entry.reload.items.map(&:catalog_link)
    assert_equal products.map(&:id), links.map(&:product_id)
    assert_equal previous, links.first.attributes
    assert links.drop(1).all? { |link| link.automatic? && link.user == @operator && !link.remember? }
    assert_equal original, [entry.reload.attributes, entry.xml.download, products.map { |p| p.reload.attributes }]
  end

  test 'repeated codes keep each invoice line and an undo is respected on reopening' do
    entry = purchase(102, code: @product.sku)
    path = match_exact_stock_entry_catalog_preview_path(entry)
    post path
    assert_equal [@product.id, @product.id], entry.reload.items.map { |item| item.catalog_link.product_id }
    assert_equal [43], StockEntries::CatalogPreview.new(entry).rows.pluck(:price)
    entry.create_simulation!(user: @operator)
    reviewed = entry.reload.simulation.attributes
    post path
    assert_equal reviewed, entry.reload.simulation.attributes
    item = entry.items.first
    delete item_stock_entry_catalog_preview_path(entry, item_id: item.id), params: { version: item.catalog_link.cache_key_with_version }
    post path
    assert_nil entry.reload.simulation
    assert item.reload.catalog_link.manual_pending?
    preview = StockEntries::CatalogPreview.new(entry)
    assert_equal [1, 0], [preview.pending, preview.ignored]
    review(entry)
    assert_nil entry.reload.confirmation
    choose(item, @small)
    post path
    assert_equal @small.id, item.reload.catalog_link.product_id
    assert item.catalog_link.manual?
  end

  test 'remembered, ignored and manually selected lines never trigger replacement' do
    choose(@entry.items.first, remember: true)
    entry = purchase(102, code: ['FORN-1', @product.sku, @product.sku])
    choose(entry.items.second, @small)
    patch item_stock_entry_catalog_preview_path(entry, item_id: entry.items.last.id), params: { outside: 1, reason: 'Amostra' }
    assert_no_difference('StockEntryItemLink.count') { post match_exact_stock_entry_catalog_preview_path(entry) }
    assert_nil entry.reload.items.first.catalog_link
    assert_equal @small.id, entry.items.second.catalog_link.product_id
    assert_equal 'Amostra', entry.items.last.catalog_link.ignored_reason
  end

  test 'a missing or mismatched XML cannot supply automatic links, manual selection remains available' do
    entry = purchase(102, code: @product.sku)
    entry.xml.attach(@entry.xml.blob)
    path = match_exact_stock_entry_catalog_preview_path(entry)
    post path
    assert_match(/XML original/, flash[:alert])
    assert_empty StockEntryItemLink.for_entry(entry)
    entry.xml.detach
    post path
    assert_empty StockEntryItemLink.for_entry(entry)
    follow_redirect!
    assert_response :success
    choose(entry.items.first)
    assert_equal @product.id, entry.reload.items.first.catalog_link.product_id
  end

  test 'a manual selection between reading the XML and saving matches wins, and stale edits are blocked' do
    entry = purchase(102, code: @product.sku)
    matcher = StockEntries::ProductMatcher.new(entry)
    choose(entry.items.first, @small)
    assert_equal 1, matcher.link_exact!(user: @operator)
    item = entry.reload.items.last
    patch item_stock_entry_catalog_preview_path(entry, item_id: item.id), params: { product_id: @small.id }
    assert_match(/outra aba/, flash[:alert])
    assert_equal [@small.id, @product.id], entry.reload.items.map { |i| i.catalog_link.product_id }
  end

  test 'an XML replacement while a comparison is in progress cancels the write' do
    entry = purchase(102, code: @product.sku)
    matcher = StockEntries::ProductMatcher.new(entry)
    StockEntry.find(entry.id).xml.attach(@entry.xml.blob)
    assert_nil matcher.link_exact!(user: @operator)
    assert_empty StockEntryItemLink.for_entry(entry)
  end

  test 'operator searches by variant and reviews weighted cost without changing the catalog or invoice' do
    original = [@product.reload.attributes, @small.reload.attributes, @entry.reload.attributes, @entry.xml.download, @entry.quantities]
    get stock_entry_path(@entry)
    assert_select "form[action='#{match_exact_stock_entry_catalog_preview_path(@entry)}'][method=post]"
    get stock_entry_catalog_preview_path(@entry, item_id: @entry.items.first.id, q: 'Legging AZ-M')
    assert_response :success
    assert_select 'input[name=product_id]', count: 1
    assert_select "input[value='#{@product.id}'][name=product_id]"
    assert_no_difference ['FiscalNote.count', 'StockPlacement.count', 'Product.count', 'ProductUpdate.count'] do
      @entry.items.each { |item| choose(item) }
      token = preview_revision(@entry)
      assert_select '#previa', text: /R\$ 43,00/
      assert_select '#previa', text: /Preencher 61062000/
      assert_select '#previa input[type=submit][value="Confirmar entrada e atualizar produtos"]'
      post stock_entry_catalog_preview_path(@entry), params: { purchase: '1', revision: token }
      post confirm_stock_entry_catalog_preview_path(@entry), params: { confirm_purchase: '0', revision: token }
      assert_nil @entry.reload.confirmation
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

  test 'a GET only suggests and duplicated identical SKUs always require selection' do
    entry = purchase(102, code: @product.sku)
    get stock_entry_catalog_preview_path(entry)
    assert_empty StockEntryItemLink.for_entry(entry)
    assert_equal 'SKU exato', StockEntries::ProductMatcher.new(entry).suggestions[@product.sku][:source]
    Product.create!(sku: @product.sku, option1: 'Outro')
    post match_exact_stock_entry_catalog_preview_path(entry)
    follow_redirect!
    assert_select 'tr', text: /Conflito entre variantes/, count: 2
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

  test 'an older invoice cannot replace a newer confirmed cost and neither can be edited' do
    newer = purchase(102, day: 3)
    newer.items.first.update!(unit_price: 48, total: 480)
    newer.items.each { |item| choose(item) }
    review(newer)
    assert_equal 45, @product.reload.cost.to_d
    @entry.items.each { |item| choose(item) }
    token = preview_revision(@entry)
    assert_select '#previa', text: /Prevalece a mais recente · NF-e 102/
    review(@entry, token:)
    assert_equal 45, @product.reload.cost.to_d
    assert_equal newer.id, @entry.reload.confirmation.product_changes.sole.newer_entry_id
    item = newer.items.first
    delete item_stock_entry_catalog_preview_path(newer, item_id: item.id), params: { version: item.reload.catalog_link.cache_key_with_version }
    choose(item, @small)
    assert_equal @product.id, item.reload.catalog_link.product_id
    assert newer.reload.confirmation
    assert newer.locked?
    assert_raises(ActiveRecord::DeleteRestrictionError) { newer.destroy! }
  end

  test 'equal issue times are blocked, a legacy simulation does not count as a confirmation' do
    other = purchase(102)
    [@entry, other].each do |entry|
      entry.items.each { |item| choose(item) }
      entry.create_simulation!(user: @operator)
    end
    assert_nil StockEntries::CatalogPreview.new(@entry.reload).rows.first[:newer]
    review(@entry)
    assert @entry.reload.confirmation
    assert StockEntries::CatalogPreview.new(other.reload).rows.first[:newer][:tie]
    review(other)
    assert_match(/mesma data/, flash[:alert])
    assert_nil other.reload.confirmation
    assert_difference({ 'StockEntryItemLink.count' => -2, 'StockEntrySimulation.count' => -1 }) { other.reload.destroy! }
    assert_equal 43, @product.reload.cost.to_d
  end

  test 'a concurrent change invalidates a review and zero NCM remains pending' do
    @entry.items.update_all(ncm: '00000000')
    @entry.items.each { |item| choose(item) }
    get stock_entry_catalog_preview_path(@entry)
    assert_select '#previa', text: /Revisar NCM ausente ou inválido/
    token = css_select('input[name=revision]').first['value']
    choose(@entry.items.last, @small)
    review(@entry, token:)
    assert_match(/mudaram/, flash[:alert])
    assert_nil @entry.reload.confirmation
  end

  test 'missing links, wrong protocol, test XML, incompatible units and invalid prices cannot update products' do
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
    assert_equal 0, StockEntryConfirmation.count
    assert_equal '35.00', @product.reload.cost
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
    assert_select "form[action='#{match_exact_stock_entry_catalog_preview_path(@entry)}']", count: 0
    post match_exact_stock_entry_catalog_preview_path(purchase(102, code: @product.sku))
    assert_redirected_to root_path
    get stock_entry_catalog_preview_path(@entry)
    assert_redirected_to root_path
    choose(@entry.items.first)
    assert_redirected_to root_path
    post stock_entry_catalog_preview_path(@entry), params: { purchase: '1' }
    assert_redirected_to root_path
    review(@entry, token: 'stale')
    assert_redirected_to root_path
    assert_equal 0, StockEntryConfirmation.count
    assert_equal 0, StockEntryItemLink.count
  end
end
