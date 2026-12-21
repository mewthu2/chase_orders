require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'
require_relative '../support/finance_factory'
require_relative '../support/nfe_company_factory'
require_relative '../support/nfe_schema'

class SupplierReturnsTest < ActionDispatch::IntegrationTest
  include NfeCompanyFactory
  include FinanceFactory
  self.fixture_table_names = []

  def setup
    Profile.find_or_create_by!(id: Profile::USER) { |p| p.name = 'Usuário' }
    @operator = finance_user
    @profile = Profile.create!(name: 'Logística devoluções')
    @profile.update!(screen_actions: { supplier_returns: 'VCXDP', stock_entries: 'VD', fiscal_notes: 'VXP', companies: 'VC' })
    @operator.profiles << @profile
    sign_in @operator
    @company = create_nfe_company(cnpj: '25405327000255', environment: :homologacao)
    @nature = create_sale_nature(@company, kind: :other, purpose: 4, cfop: '?202', final_consumer: false,
                                 description: 'Devolução de compra', pis_cst: '49', cofins_cst: '49')
    @entry = purchase
    @one, @two = @entry.items.map { |i| i.id.to_s }
  end

  def purchase(number = 234, buyer: @company, protocol: nil, extra: '', state: 'SP', cfop: '6101', expenses: '')
    digits = "#{Company::STATES.fetch(state)}26121122233300018155001#{format('%09d', number)}112345678"
    key = digits + Nfe::XmlBuilder.access_key_check_digit(digits).to_s
    lines = [10, 15].map.with_index(1) do |price, i|
      <<~XML
        <det nItem="#{i}"><prod><cProd>Ab-1</cProd><cEAN>SEM GTIN</cEAN><xProd>Calça azul #{i}</xProd>
        <NCM>61062000</NCM><CFOP>#{cfop}</CFOP><uCom>PC</uCom><qCom>3</qCom>
        <vUnCom>#{price}</vUnCom><vProd>#{price * 3}</vProd><uTrib>PC</uTrib><qTrib>3</qTrib>
        <vFrete>1.00</vFrete><vDesc>1.00</vDesc>#{expenses}<indTot>1</indTot></prod>
        <imposto><ICMS><ICMS00><orig>0</orig><CST>00</CST><modBC>3</modBC><vBC>#{price * 3}</vBC>
        <pICMS>7.00</pICMS><vICMS>#{price * 0.21}</vICMS></ICMS00></ICMS>#{extra}</imposto></det>
      XML
    end.join
    xml = <<~XML
      <nfeProc xmlns="http://www.portalfiscal.inf.br/nfe"><NFe><infNFe Id="NFe#{key}">
      <ide><mod>55</mod><nNF>#{number}</nNF><serie>1</serie><tpAmb>1</tpAmb><tpNF>1</tpNF><finNFe>1</finNFe>
      <dhEmi>2026-12-01T10:00:00-03:00</dhEmi></ide>
      <emit><CNPJ>11222333000181</CNPJ><xNome>Fornecedor teste</xNome><IE>123456789</IE>
      <enderEmit><xLgr>Rua B</xLgr><nro>1</nro><xBairro>Centro</xBairro><cMun>3550308</cMun>
      <xMun>São Paulo</xMun><UF>#{state}</UF><CEP>01001000</CEP></enderEmit></emit>
      <dest><CNPJ>#{buyer.cnpj}</CNPJ></dest>#{lines}</infNFe></NFe>
      <protNFe><infProt><tpAmb>1</tpAmb><nProt>123000000000001</nProt><cStat>100</cStat>
      <chNFe>#{protocol || key}</chNFe></infProt></protNFe></nfeProc>
    XML
    StockEntries::XmlImport.call(xml, user: @operator)
  end

  def revision(entry = @entry)
    StockEntries::ReturnBalance.new(entry.reload).revision
  end

  def draft(quantities = { @one => '1' }, entry: @entry, **options)
    post draft_supplier_return_path(entry), params: {
      reason: 'Defeito', nature_id: @nature.id, freight_mode: '1', quantities:, revision: revision(entry)
    }.merge(options)
  end

  test 'pesquisa por código, atalho da entrada e rascunho parcial assinado com referência única e ICMS da compra' do
    get supplier_returns_path(q: 'Ab-1')
    assert_response :success
    assert_select "a[href='#{supplier_return_path(@entry)}']"
    get stock_entry_path(@entry)
    assert_select "a[href='#{supplier_return_path(@entry)}']"
    get supplier_return_path(@entry)
    assert_response :success
    assert_select 'input.return-qty', count: 2
    token = css_select('input[name=revision]').first['value']
    original = @entry.xml.download
    assert_no_difference ['StockPlacement.count', 'ProductUpdate.count'] do
      assert_difference ['FiscalNote.count', 'SupplierReturn.count'] do
        draft({ @one => '0', @two => '1' }, revision: token, company_id: 99, environment: 'producao', unit_price: 1)
        assert_response :see_other
      end
    end
    note = SupplierReturn.last.fiscal_note
    assert note.homologacao?
    assert note.rascunho?
    assert_equal @operator, note.supplier_return.user
    assert_equal @entry, note.supplier_return.stock_entry
    assert_equal 15.to_d, note.total_value
    assert_equal original, @entry.reload.xml.download
    xml = note.xml.download
    assert_empty NfeSchema.errors(xml)
    doc = Nokogiri::XML(xml).remove_namespaces!
    assert_equal [@entry.access_key], doc.xpath('//NFref/refNFe').map(&:text)
    assert_equal ['Ab-1'], doc.xpath('//det/prod/cProd').map(&:text)
    { 'ide/finNFe' => '4', 'ide/tpNF' => '1', 'dest/CNPJ' => @entry.supplier_cnpj, 'emit/CNPJ' => @company.cnpj,
      'prod/CFOP' => '6202', 'prod/vProd' => '15.00', 'prod/vDesc' => '0.33', 'prod/vFrete' => '0.33',
      'ICMS00/pICMS' => '7.0000', 'ICMS00/vICMS' => '1.05', 'detPag/tPag' => '90', 'transp/modFrete' => '1' }.each do |path, value|
      assert_equal value, doc.at_xpath("//#{path}").text, path
    end
    assert_includes doc.at_xpath('//infCpl').text, 'Defeito'
    get supplier_return_path(@entry)
    assert_response :success
    assert_select '#historico', text: /Linha 2/
    get fiscal_note_path(note)
    assert_select 'a', text: /Entrada nº 234/
    get xml_supplier_return_path(@entry, note_id: note.id)
    assert_equal xml.b, response.body.b
    get danfe_supplier_return_path(@entry, note_id: note.id)
    assert_equal 'application/pdf', response.media_type
  end

  test 'total, distribuição de centavos, saldo por linha, cancelamento e exclusão de rascunho' do
    stale = revision
    draft
    first = SupplierReturn.last.fiscal_note
    assert_no_difference 'FiscalNote.count' do
      draft({ @two => '1' }, revision: stale)
      assert_response :unprocessable_entity
      draft({ @one => '3' })
      assert_response :unprocessable_entity
    end
    first.update!(status: :erro)
    assert_equal 2, StockEntries::ReturnBalance.new(@entry).available(@entry.items.first)
    first.update!(status: :autorizada)
    draft({ @one => 2, @two => 3 })
    second = SupplierReturn.last.fiscal_note
    assert_equal 65, second.total_value
    assert_equal '1.67', Nokogiri::XML(second.xml.download).remove_namespaces!.at_xpath('//ICMSTot/vFrete').text
    get supplier_return_path(@entry)
    assert_select 'input.return-qty', count: 0
    delete stock_entry_path(@entry)
    assert StockEntry.exists?(@entry.id)
    delete discard_supplier_return_path(@entry, note_id: first.id)
    assert FiscalNote.exists?(first.id)
    delete discard_supplier_return_path(@entry, note_id: second.id)
    assert_not FiscalNote.exists?(second.id)
    assert_equal 1, @entry.supplier_returns.count
    assert_equal second.number, @company.reload.current_nfe_number
    first.update!(status: :cancelada)
    assert_equal 3, StockEntries::ReturnBalance.new(@entry).available(@entry.items.first)
  end

  test 'recusa campos inválidos, item alheio, natureza de venda, protocolo divergente e IPI' do
    foreign = purchase(235, protocol: '0' * 44)
    ipi = purchase(236, extra: '<IPI><IPITrib><vIPI>2.00</vIPI></IPITrib></IPI>')
    sale = create_sale_nature(@company)
    assert_no_difference ['FiscalNote.count', 'SupplierReturn.count', '@company.reload.current_nfe_number'] do
      ['0', '1.5', '-1', '1e0', '4', 'NaN'].each do |value|
        draft({ @one => value })
        assert_response :unprocessable_entity
      end
      draft({ foreign.items.first.id.to_s => 1 })
      draft(nature_id: sale.id)
      draft(reason: 'Outro')
      draft(freight_mode: '10')
      draft({ foreign.items.first.id.to_s => 1 }, entry: foreign)
      draft({ ipi.items.first.id.to_s => 1 }, entry: ipi)
      assert_match(/Tributação especial/, response.body)
      @nature.update!(active: false)
      draft
      assert_select 'input.return-qty', count: 0
    end
  end

  test 'não lista outra filial nem aceita trocar a entrada ou o id da nota nas ações' do
    foreign = purchase(235, buyer: create_nfe_company(cnpj: '08980135000172'))
    get supplier_returns_path
    assert_select "a[href='#{supplier_return_path(foreign)}']", count: 0
    get supplier_return_path(foreign)
    assert_response :not_found
    assert_no_difference 'FiscalNote.count' do
      post draft_supplier_return_path(foreign)
      assert_response :not_found
    end
    draft
    note = SupplierReturn.last.fiscal_note
    get xml_supplier_return_path(purchase(236), note_id: note.id)
    assert_response :not_found
  end

  test 'transmissão explícita, consulta inconclusiva, autorização e proteção contra reenvio' do
    draft
    note = SupplierReturn.last.fiscal_note
    client = Object.new
    calls = []
    replies = [
      '<cStat>108</cStat><xMotivo>Serviço paralisado</xMotivo>',
      "<cStat>100</cStat><protNFe><infProt><chNFe>#{note.access_key}</chNFe><cStat>100</cStat>" \
        '<dhRecbto>2026-12-21T11:00:00-03:00</dhRecbto><nProt>123456789012345</nProt></infProt></protNFe>'
    ]
    client.define_singleton_method(:authorize) do |_, batch_id:|
      calls << :authorize
      raise Nfe::Sefaz::Client::Error, 'sem resposta'
    end
    client.define_singleton_method(:consult) do |key|
      calls << key
      Nokogiri::XML(%(<retConsSitNFe xmlns="http://www.portalfiscal.inf.br/nfe">#{replies.shift}</retConsSitNFe>))
    end
    path = transmit_supplier_return_path(@entry, note_id: note.id)
    Nfe::Sefaz::Client.stub(:new, client) do
      post path
      assert_response :see_other
      assert note.reload.erro?
      post path
      post path, params: { consult: '1' }
      assert note.reload.erro?
      assert_equal 2, StockEntries::ReturnBalance.new(@entry).available(@entry.items.first)
      post consult_fiscal_note_path(note)
      assert note.reload.autorizada?
      assert_equal '123456789012345', note.protocol
      post path
      post transmit_fiscal_note_path(note)
      assert_equal [:authorize, note.access_key, note.access_key], calls
    end
  end

  test 'rascunho de produção bloqueado se a empresa voltar a homologação e saldos independentes' do
    @company.update!(environment: :producao)
    draft({ @one => 3, @two => 3 })
    note = SupplierReturn.last.fiscal_note
    assert note.producao?
    @company.update!(environment: :homologacao)
    post transmit_supplier_return_path(@entry, note_id: note.id)
    assert note.reload.rascunho?
    assert_match(/homologação/, flash[:alert])
    draft({ @one => 3, @two => 3 })
    assert SupplierReturn.last.fiscal_note.homologacao?
    assert_equal 2, @entry.supplier_returns.count
  end

  test 'rejeição libera o saldo, consulta tardia não reabre e pesquisa encontra o SKU vinculado' do
    product = Product.create!(sku: 'HONEY-AZ-P', shopify_product_name: 'Calça azul')
    @entry.items.first.create_catalog_link!(product:, user: @operator)
    get supplier_returns_path(q: 'HONEY-AZ-P')
    assert_select "a[href='#{supplier_return_path(@entry)}']"
    get supplier_return_path(@entry)
    assert_select 'tr', text: /HONEY-AZ-P/
    draft({ @one => '3' })
    note = SupplierReturn.last.fiscal_note
    note.update!(status: :rejeitada, sefaz_status_code: '539')
    assert_equal 3, StockEntries::ReturnBalance.new(@entry).available(@entry.items.first)
    post consult_fiscal_note_path(note)
    assert note.reload.rejeitada?
    draft({ @one => '3' })
    assert_equal note.number + 1, SupplierReturn.last.fiscal_note.number
    get supplier_returns_path(tab: 'pendentes')
    assert_select 'tr', text: /Gerada, falta emitir/
  end

  test 'atalho de cadastro não salva nem define CFOP e filtra naturezas sem vínculo' do
    assert_no_difference 'OperationNature.count' do
      get new_operation_nature_path(supplier_return: 1)
      assert_response :success
      assert_select '#operation_nature_purpose option[selected][value="4"]'
      assert_select '#operation_nature_company_id option[selected][value=?]', @company.id.to_s
      assert_select '#operation_nature_cfop' do |nodes|
        assert nodes.first['value'].blank?
      end
    end
    @company.nature_links.delete_all
    assert_no_difference 'FiscalNote.count' do
      draft
      assert_response :unprocessable_entity
      assert_select 'a', text: 'Cadastrar natureza'
    end
  end

  test 'mesma UF, rateio de seguro e despesas e bloqueio de transferência' do
    entry = purchase(255, state: 'MG', cfop: '5101', expenses: '<vSeg>1.50</vSeg><vOutro>0.60</vOutro>')
    draft({ entry.items.first.id.to_s => '1' }, entry:)
    note = SupplierReturn.last.fiscal_note
    assert_equal '5202', note.cfop_summary
    assert_equal 10.70.to_d, note.total_value
    assert_empty NfeSchema.errors(note.xml.download)
    transfer = purchase(256, cfop: '6152')
    assert_no_difference 'FiscalNote.count' do
      draft({ transfer.items.first.id.to_s => '1' }, entry: transfer)
      assert_response :unprocessable_entity
      assert_match(/não é uma venda comum/, response.body)
    end
  end

  test 'só ver não permite gerar, exportar, descartar ou emitir' do
    draft
    note = SupplierReturn.last.fiscal_note
    @profile.update!(screen_actions: { supplier_returns: 'V' })
    get supplier_return_path(@entry)
    assert_select '#return-submit, #historico form', count: 0
    assert_no_difference 'FiscalNote.count' do
      draft
      assert_response :redirect
      get xml_supplier_return_path(@entry, note_id: note.id)
      assert_response :redirect
      delete discard_supplier_return_path(@entry, note_id: note.id)
      assert_response :redirect
      post transmit_supplier_return_path(@entry, note_id: note.id)
      assert_response :redirect
    end
    assert note.reload.rascunho?
  end
end
