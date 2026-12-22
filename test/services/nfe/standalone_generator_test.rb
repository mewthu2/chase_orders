require 'test_helper'
require 'webmock/minitest'
require_relative '../../support/nfe_company_factory'
require_relative '../../support/nfe_schema'

# Nota avulsa: transferência entre empresas, destino digitado e devolução a fornecedor com a chave obrigatória.
class Nfe::StandaloneGeneratorTest < ActiveSupport::TestCase
  include NfeCompanyFactory
  self.fixture_table_names = []
  NS = { 'n' => 'http://www.portalfiscal.inf.br/nfe' }.freeze
  SUPPLIER = '08980135000172'.freeze

  def setup
    @company = create_nfe_company
    @branch = create_nfe_company(cnpj: '11.222.333/0002-62', legal_name: 'Chase Brasil Filial', city: 'Contagem', city_ibge_code: '3118601')
    @transfer = create_sale_nature(@company, description: 'Transferência', kind: :transfer, default_for_kind: false, cfop: '?152', pis_cst: '08', cofins_cst: '08', final_consumer: false)
    @return = create_sale_nature(@company, description: 'Devolução de compra', kind: :other, default_for_kind: false, purpose: 4, cfop: '?202',
                                           cfop_interstate_non_contributor: nil, final_consumer: false, difal: false, pis_cst: '49', cofins_cst: '49')
    Product.create!(sku: 'SKU-1', ncm: '61091000', shopify_product_name: 'Camiseta')
  end

  def key_for(cnpj: SUPPLIER, number: 2191)
    base = "422612#{cnpj}55001#{format('%09d', number)}112345678"
    base + Nfe::XmlBuilder.access_key_check_digit(base).to_s
  end

  def supplier_form = { name: 'Fornecedor SC', document: SUPPLIER, ie_indicator: '1', state_registration: '255123456', street: 'Rua B', number: '5',
                        neighbourhood: 'Centro', city: 'Blumenau', state: 'SC', zip: '89010-000', city_ibge_code: '4202404' }

  def create_entry(ipi: '0.00', icms: '<ICMS00><orig>0</orig><CST>00</CST><modBC>3</modBC><vBC>90.00</vBC><pICMS>7.0000</pICMS><vICMS>6.30</vICMS></ICMS00>', company: @company)
    key = key_for
    xml = <<~XML
      <NFe xmlns="http://www.portalfiscal.inf.br/nfe"><infNFe Id="NFe#{key}" versao="4.00"><ide><nNF>2191</nNF></ide>
      <emit><CNPJ>#{SUPPLIER}</CNPJ><xNome>Fornecedor SC</xNome><enderEmit><xLgr>Rua B</xLgr><nro>5</nro><xBairro>Centro</xBairro><cMun>4202404</cMun>
      <xMun>Blumenau</xMun><UF>SC</UF><CEP>89010000</CEP></enderEmit><IE>255123456</IE><CRT>3</CRT></emit>
      <det nItem="1"><prod><cProd>tai-1</cProd><xProd>TAILOR P</xProd><NCM>61062000</NCM><CFOP>6101</CFOP><uCom>PC</uCom><qCom>10.0000</qCom>
      <vUnCom>10.0000</vUnCom><vProd>100.00</vProd><vDesc>10.00</vDesc></prod><imposto><ICMS>#{icms}</ICMS></imposto></det>
      <total><ICMSTot><vST>0.00</vST><vIPI>#{ipi}</vIPI></ICMSTot></total></infNFe></NFe>
    XML
    entry = StockEntry.create!(company: company, access_key: key, number: 2191, series: 1, supplier_name: 'Fornecedor SC', issued_at: Time.zone.local(2026, 12, 1, 12))
    entry.xml.attach(io: StringIO.new(xml), filename: 'nota.xml')
    entry
  end

  def generate(form, nature: @transfer, **options)
    Nfe::StandaloneGenerator.call(company: @company, nature: nature, form: form, **options)
  end

  def transfer_form(quantity: '2') = { recipient_mode: 'empresa', recipient_company_id: @branch.id,
                                       items: { '0' => { sku: 'SKU-1', quantity: quantity, unit_price: '1.050,50' } } }

  def return_form(quantity: '4') = { reference_key: key_for, items: { '0' => { position: '1', quantity: quantity } } }

  def error_of(&) = assert_raises(Nfe::StandaloneGenerator::Error, &).message

  def doc(note) = Nokogiri::XML(note.xml.download)
  def at(doc, path) = doc.at_xpath("//#{path.split('/').map { |p| "n:#{p}" }.join('/')}", NS)&.text

  test 'empresa interna: rascunho valido no schema, com os dados do cadastro' do
    number = @company.current_nfe_number
    note = generate(transfer_form)

    assert note.rascunho? && note.standalone?
    assert_equal number, note.number
    assert_equal number + 1, @company.reload.current_nfe_number
    assert_equal BigDecimal('2101'), note.total_value
    assert_equal 'transferencia', note.purpose
    xml = doc(note)
    assert_equal [], NfeSchema.errors(note.xml.download)
    assert_equal '5152', at(xml, 'CFOP')
    assert_equal '11222333000262', at(xml, 'dest/CNPJ')
    assert_equal '61091000', at(xml, 'prod/NCM')
    assert_nil at(xml, 'refNFe')
  end

  test 'corrigir o rascunho usa o mesmo registro e o mesmo numero' do
    note = generate(transfer_form)
    fixed = generate(transfer_form(quantity: '3'), replaces: note)

    assert_equal [note.id, note.number], [fixed.id, fixed.number]
    assert_equal BigDecimal('3151.5'), fixed.total_value
    assert_equal note.number + 1, @company.reload.current_nfe_number
  end

  test 'nota autorizada nao e substituida' do
    note = generate(transfer_form)
    note.update_columns(status: FiscalNote.statuses['autorizada'])
    assert_match 'já foi autorizada', error_of { generate(transfer_form, replaces: note) }
  end

  test 'numero tomado na sefaz (539) pega o proximo' do
    note = generate(transfer_form)
    note.update_columns(status: FiscalNote.statuses['rejeitada'], sefaz_status_code: '539')
    assert_equal note.number + 1, generate(transfer_form, replaces: note).number
  end

  test 'devolucao exige a chave valida' do
    assert_match 'coloque a chave', error_of { generate({ items: {} }, nature: @return) }
    assert_match 'não é válida', error_of { generate({ reference_key: '1' * 44, items: {} }, nature: @return) }
  end

  test 'devolucao pela nota de entrada: fornecedor, desconto proporcional e aliquota do xml' do
    create_entry
    note = generate(return_form, nature: @return)
    xml = doc(note)

    assert_equal [], NfeSchema.errors(note.xml.download)
    assert_equal %w[4 6202], [at(xml, 'ide/finNFe'), at(xml, 'CFOP')]
    assert_equal key_for, at(xml, 'NFref/refNFe')
    assert_equal SUPPLIER, at(xml, 'dest/CNPJ')
    assert_equal %w[tai-1 40.00 4.00], [at(xml, 'cProd'), at(xml, 'prod/vProd'), at(xml, 'prod/vDesc')]
    assert_equal %w[36.00 7.0000 2.52], [at(xml, 'ICMS00/vBC'), at(xml, 'ICMS00/pICMS'), at(xml, 'ICMS00/vICMS')]
    assert_equal BigDecimal('36'), note.total_value
    assert_equal '90', at(xml, 'detPag/tPag')
    assert_match "NF-e nº 2191, série 1, de 01/12/2026, chave #{key_for}", at(xml, 'infCpl')
    assert_equal 'devolucao', note.purpose
  end

  test 'nao devolve mais do que entrou, somando as devolucoes anteriores' do
    create_entry
    first = generate(return_form(quantity: '7'), nature: @return)
    assert_match 'até 3', error_of { generate(return_form, nature: @return) }
    assert_equal BigDecimal('90'), generate(return_form(quantity: '10'), nature: @return, replaces: first).total_value
  end

  test 'devolucao recusa imposto que nao sabe repetir e empresa diferente da que recebeu' do
    entry = create_entry(ipi: '5.00')
    assert_match 'IPI', error_of { generate(return_form, nature: @return) }
    entry.update_columns(company_id: @branch.id)
    assert_match 'precisa sair por ela', error_of { generate(return_form, nature: @return) }
  end

  test 'devolucao recusa natureza tributada quando a entrada nao destacou icms' do
    create_entry(icms: '<ICMSSN102><orig>0</orig><CSOSN>102</CSOSN></ICMSSN102>')
    assert_match 'mesma tributação', error_of { generate(return_form, nature: @return) }
  end

  test 'devolucao sem a nota no honey usa o digitado e confere o emitente da chave' do
    form = { recipient_mode: 'outro', recipient: supplier_form, reference_key: key_for, items: [{ sku: 'SKU-1', quantity: '1', unit_price: '10' }] }
    note = generate(form, nature: @return)
    assert_equal [], NfeSchema.errors(note.xml.download)
    assert_equal key_for, at(doc(note), 'NFref/refNFe')

    other = form.merge(reference_key: key_for(cnpj: '34028316900520'))
    assert_match 'diferente do destinatário', error_of { generate(other, nature: @return) }
  end

  test 'item fora do cadastro precisa de ncm, quantidade e valor' do
    form = transfer_form.merge(items: [{ sku: '', description: 'Mesa', quantity: '', unit_price: '' }])
    message = error_of { generate(form) }
    ['NCM do 1º produto', 'quantidade', 'valor unitário'].each { |text| assert_match text, message }
    note = generate(transfer_form.merge(items: [{ sku: '', description: 'Mesa', ncm: '94036000', quantity: '1', unit_price: '500' }]))
    assert_equal %w[AV001 Mesa], [at(doc(note), 'cProd'), note.standalone_data['items'][0]['description']]
  end
end
