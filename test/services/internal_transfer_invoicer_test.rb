require 'test_helper'
require 'minitest/mock'
require_relative '../support/nfe_company_factory'
require_relative '../support/nfe_schema'

class InternalTransferInvoicerTest < ActiveSupport::TestCase
  include NfeCompanyFactory
  NS = { 'n' => 'http://www.portalfiscal.inf.br/nfe' }.freeze

  def setup
    @origin_company = create_nfe_company
    @destination_company = create_nfe_company(legal_name: 'Chase Rio Comercio Ltda', cnpj: '45.723.174/0001-10', state_registration: '87654321',
                                              street: 'Av. das Américas', number: '4666', neighbourhood: 'Barra da Tijuca', city: 'Rio de Janeiro',
                                              city_ibge_code: '3304557', state: 'RJ', zip: '22640-102')
    @bh = Location.create!(slug: 'bh_shopping', name: 'BH Shopping', shopify_location_id: '222', company: @origin_company)
    @rj = Location.create!(slug: 'rj', name: 'Barra Shopping', shopify_location_id: '333', company: @destination_company)
    @requester = User.create!(name: 'Solicitante', email: 'solicitante_inv@example.com', password: 'password123')
    @origin_company.operation_natures.create!(description: 'Transferência de mercadoria', kind: :transfer, cfop: '?152',
                                              final_consumer: false, icms_situation: '41', pis_cst: '49', cofins_cst: '49')
    @product = Product.create!(sku: 'SKU-A', shopify_product_name: 'Camiseta', shopify_inventory_item_id: '9001', ncm: '61091000', cost: '35.50', price: '129.90')
  end

  def build_shipment(origin: @bh, destination: @rj, quantity: 3)
    transfer = InternalTransfer.new(destination_location: destination, requested_by: @requester, approval_status: :aprovada)
    shipment = transfer.shipments.build(origin_location: origin)
    shipment.items.build(product: @product, quantity: quantity)
    transfer.save!
    shipment.update!(status: :reservado)
    shipment.items.each { |item| item.update!(status: :reserved) }
    shipment.reload
  end

  def authorize = ->(note, **) { note.update!(status: :autorizada, protocol: '131000000000001'); note }

  test 'emits the transfer note from the origin store company to the destination store company, at cost' do
    shipment = build_shipment
    note = Nfe::Transmitter.stub(:call, authorize) { InternalTransferInvoicer.call(shipment) }

    assert note.autorizada?
    assert_equal shipment, note.internal_transfer_shipment
    assert_equal @origin_company, note.company
    assert_equal 'Transferência de mercadoria', note.operation_nature
    assert_equal '6152', note.cfop_summary, 'MG → RJ usa o CFOP de transferência para outro estado'
    assert_equal BigDecimal('106.50'), note.total_value

    xml = note.xml.download
    assert_equal [], NfeSchema.errors(xml)
    doc = Nokogiri::XML(xml)
    assert_equal '45723174000110', doc.at_xpath('//n:dest/n:CNPJ', NS).text
    assert_equal '0', doc.at_xpath('//n:ide/n:indFinal', NS).text
    assert_match(/Transferência interna nº #{shipment.internal_transfer_id} - ORIGEM: BH Shopping \(CNPJ 11\.222\.333\/0001-81, .*\) -> DESTINO: Barra Shopping \(CNPJ 45\.723\.174\/0001-10, /,
                 doc.at_xpath('//n:infCpl', NS).text)
    assert_equal '410', doc.at_xpath('//n:det/n:imposto/n:IBSCBS/n:CST', NS).text, 'transferência entre filiais: não incidência de IBS/CBS'
    assert_equal '410002', doc.at_xpath('//n:det/n:imposto/n:IBSCBS/n:cClassTrib', NS).text
    assert_nil doc.at_xpath('//n:det/n:imposto/n:IBSCBS/n:gIBSCBS', NS)
    assert_equal '0.00', doc.at_xpath('//n:total/n:IBSCBSTot/n:vBCIBSCBS', NS).text
    assert_equal '106.50', doc.at_xpath('//n:total/n:vNFTot', NS).text
  end

  # "Emitir nota e enviar" gera e transmite dentro do with_lock da remessa: o XML tem de estar no storage
  # já ali (antes subia só no commit e o transmissor caía em NoSuchKey, 500).
  test 'the signed XML can be read inside the shipment lock, before the commit' do
    shipment = build_shipment
    read_xml = ->(note, **) { note.xml.download.then { |xml| assert_includes xml, '<NFe' }; authorize.call(note) }

    note = shipment.with_lock { Nfe::Transmitter.stub(:call, read_xml) { InternalTransferInvoicer.call(shipment) } }

    assert note.autorizada?
  end

  test 'the ICMS exception for the destination state overrides the rate, CFOP and notes' do
    nature = @origin_company.operation_natures.transfer.first
    nature.update!(icms_situation: '00', icms_rate: 18, notes: 'Remessa em transferência.', cfop: '?152',
                   icms_exceptions_attributes: [
                     { destination_states: %w[RJ], origin_states: %w[CE], icms_rate: 4, cfop: '6949' },
                     { destination_states: %w[RJ SP], origin_states: %w[MG], icms_rate: 10, cfop: '6152',
                       notes: 'Remessa em transferência.', fisco_notes: 'Exceção RJ' }
                   ])
    shipment = build_shipment
    note = Nfe::Transmitter.stub(:call, authorize) { InternalTransferInvoicer.call(shipment) }

    xml = note.xml.download
    assert_equal [], NfeSchema.errors(xml)
    doc = Nokogiri::XML(xml)
    assert_equal '6152', doc.at_xpath('//n:det/n:prod/n:CFOP', NS).text, 'a exceção de emitente CE não vale para MG'
    assert_equal '10.0000', doc.at_xpath('//n:ICMS00/n:pICMS', NS).text, 'a alíquota da exceção substitui a interestadual de 12%'
    assert_equal '10.65', doc.at_xpath('//n:ICMS00/n:vICMS', NS).text
    assert_equal 1, doc.at_xpath('//n:infCpl', NS).text.scan('Remessa em transferência.').size, 'observação igual não repete'
    assert_equal 'Exceção RJ', doc.at_xpath('//n:infAdFisco', NS).text
  end

  test 'without a transfer nature linked to the company the note is not issued' do
    @origin_company.nature_links.destroy_all
    error = assert_raises(StandardError) { Nfe::Transmitter.stub(:call, authorize) { InternalTransferInvoicer.call(build_shipment) } }
    assert_match(/Vincule uma natureza de operação de transferência/, error.message)
  end

  test 'uses the default transfer nature of the company when there is one' do
    @origin_company.operation_natures.create!(description: 'Transferência entre filiais', kind: :transfer, default_for_kind: true, cfop: '?152',
                                              final_consumer: true, icms_situation: '41', pis_cst: '49', cofins_cst: '49')
    note = Nfe::Transmitter.stub(:call, authorize) { InternalTransferInvoicer.call(build_shipment) }

    assert_equal 'Transferência entre filiais', note.operation_nature
    assert_equal '6152', note.cfop_summary
    assert_equal '0', Nokogiri::XML(note.xml.download).at_xpath('//n:ide/n:indFinal', NS).text, 'transferência nunca é para consumidor final'
  end

  test 'stores of the same company need no note' do
    @rj.update_column(:company_id, @origin_company.id) # o cadastro não deixa (uma loja por empresa), mas o envio não quebra

    assert_nil InternalTransferInvoicer.call(build_shipment)
    assert_equal 0, FiscalNote.count
  end

  test 'a store without a company blocks the shipment' do
    @rj.update!(company: nil)

    error = assert_raises(InternalTransferInvoicer::Error) { InternalTransferInvoicer.call(build_shipment) }
    assert_match(/Barra Shopping ainda não está ligada a uma empresa/, error.message)
  end

  test 'a rejected note is replaced by a new one with the same number on the next try' do
    shipment = build_shipment
    reject = ->(note, **) { note.update!(status: :rejeitada, sefaz_status_code: '225', error_message: 'Rejeição 225: Falha no Schema XML'); note }
    first = Nfe::Transmitter.stub(:call, reject) { InternalTransferInvoicer.call(shipment) }
    assert first.rejeitada?

    second = Nfe::Transmitter.stub(:call, authorize) { InternalTransferInvoicer.call(shipment) }

    assert second.autorizada?
    assert_equal first.number, second.number
    assert_equal 1, shipment.fiscal_notes.count
  end

  test 'a note rejected because the number already exists at SEFAZ (539) is redone with the next number' do
    shipment = build_shipment
    reject = ->(note, **) { note.update!(status: :rejeitada, sefaz_status_code: '539', error_message: 'Rejeição 539: duplicidade'); note }
    first = Nfe::Transmitter.stub(:call, reject) { InternalTransferInvoicer.call(shipment) }
    assert first.rejeitada?

    second = Nfe::Transmitter.stub(:call, authorize) { InternalTransferInvoicer.call(shipment) }

    assert second.autorizada?
    assert_equal first.number + 1, second.number
    assert_equal 2, shipment.fiscal_notes.count
  end

  test 'a note left without a SEFAZ answer is consulted instead of emitting another one' do
    shipment = build_shipment
    fail_comm = ->(note, **) { note.update!(status: :erro, error_message: 'timeout'); note }
    first = Nfe::Transmitter.stub(:call, fail_comm) { InternalTransferInvoicer.call(shipment) }

    calls = []
    consult = ->(note, **opts) { calls << opts; note.update!(status: :autorizada); note }
    second = Nfe::Transmitter.stub(:call, consult) { InternalTransferInvoicer.call(shipment) }

    assert_equal first, second
    assert second.autorizada?
    assert_equal [{ consult: true }], calls
  end

  test 'missing fiscal data is reported before anything is sent' do
    @product.update!(ncm: nil, cost: nil, price: nil)

    error = assert_raises(InternalTransferInvoicer::Error) { InternalTransferInvoicer.call(build_shipment) }
    assert_match(/NCM do SKU SKU-A/, error.message)
    assert_match(/custo ou preço do SKU SKU-A/, error.message)
    assert_equal 0, FiscalNote.count
  end
end
