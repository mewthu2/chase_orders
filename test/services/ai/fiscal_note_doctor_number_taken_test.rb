require 'test_helper'
require 'minitest/mock'
require_relative '../../support/nfe_company_factory'

# Rejeição 539 (número já usado na SEFAZ por outro sistema que divide a série): o agente refaz a nota da
# remessa com o próximo número, sem IA; e a mesma nota recusada de novo por outro motivo é lida de novo.
class Ai::FiscalNoteDoctorNumberTakenTest < ActiveSupport::TestCase
  include NfeCompanyFactory

  def setup
    AiAgentSetting.current.update!(enabled: true)
    @origin = create_nfe_company
    @origin.update!(environment: :producao)
    destination = create_nfe_company(legal_name: 'Chase Rio Comercio Ltda', cnpj: '45.723.174/0001-10', state_registration: '87654321',
                                     street: 'Av. das Américas', number: '4666', neighbourhood: 'Barra da Tijuca', city: 'Rio de Janeiro',
                                     city_ibge_code: '3304557', state: 'RJ', zip: '22640-102')
    bh = Location.create!(slug: 'bh_shopping', name: 'BH Shopping', shopify_location_id: '222', company: @origin)
    rj = Location.create!(slug: 'rj', name: 'Barra Shopping', shopify_location_id: '333', company: destination)
    requester = User.create!(name: 'Solicitante', email: 'solicitante_doc@example.com', password: 'password123')
    @origin.operation_natures.create!(description: 'Transferência de mercadoria', kind: :transfer, cfop: '?152',
                                      final_consumer: false, icms_situation: '41', pis_cst: '49', cofins_cst: '49')
    product = Product.create!(sku: 'SKU-A', shopify_product_name: 'Camiseta', shopify_inventory_item_id: '9001', ncm: '61091000', cost: '35.50', price: '129.90')
    transfer = InternalTransfer.new(destination_location: rj, requested_by: requester, approval_status: :aprovada)
    @shipment = transfer.shipments.build(origin_location: bh)
    @shipment.items.build(product: product, quantity: 2)
    transfer.save!
    @shipment.update!(status: :reservado)
    @shipment.reload
  end

  def taken = ->(note, **) { note.update_columns(status: FiscalNote.statuses[:rejeitada], sefaz_status_code: '539', sefaz_message: "Duplicidade nº #{note.number}"); note.reload }
  def authorize = ->(note, **) { note.update_columns(status: FiscalNote.statuses[:autorizada], sefaz_status_code: '100', sefaz_message: 'Autorizado'); note.reload }

  def enabled_doctor
    AiAgentSetting.stub(:on?, true) { yield }
  end

  test 'número tomado: refaz a nota da remessa com o próximo número e transmite' do
    first = Nfe::Transmitter.stub(:call, taken) { InternalTransferInvoicer.call(@shipment) }

    enabled_doctor { Nfe::Transmitter.stub(:call, authorize) { Ai::FiscalNoteDoctor.call(first) } }

    second = @shipment.fiscal_notes.order(:id).last
    assert second.autorizada?
    assert_equal first.number + 1, second.number
    fix = AiFix.last
    assert_equal ['aplicada', first.id], [fix.status, fix.record_id]
    assert_includes fix.summary, "Refiz a nota com o nº #{second.number}: autorizada"
    assert_includes fix.summary, 'falta clicar em Enviar'
    assert Ai::FiscalNoteDoctor.analyzed?(first)
  end

  test 'nota que já tem outra mais nova na mesma remessa não é refeita' do
    first = Nfe::Transmitter.stub(:call, taken) { InternalTransferInvoicer.call(@shipment) }
    Nfe::Transmitter.stub(:call, taken) { InternalTransferInvoicer.call(@shipment) }

    assert_no_difference -> { FiscalNote.count } do
      enabled_doctor { Ai::FiscalNoteDoctor.call(first) }
    end
  end

  test 'para depois de muitos números tomados seguidos e pede para acertar o próximo número' do
    note = nil
    Ai::FiscalNoteDoctor::NUMBER_TAKEN_LIMIT.times { note = Nfe::Transmitter.stub(:call, taken) { InternalTransferInvoicer.call(@shipment) } }

    assert_no_difference -> { FiscalNote.count } do
      enabled_doctor { Ai::FiscalNoteDoctor.call(note) }
    end
    fix = AiFix.last
    assert_equal 'sem_alteracao', fix.status
    assert_includes fix.summary, 'acerte o Próximo número'
  end

  test 'a mesma nota recusada de novo por outro motivo volta a ser analisada' do
    note = Nfe::Transmitter.stub(:call, taken) { InternalTransferInvoicer.call(@shipment) }
    note.update_columns(sefaz_status_code: '225', sefaz_message: 'Falha no Schema XML')
    AiFix.log!(kind: 'nota_fiscal', status: 'sem_alteracao', subject: 'NF-e', record: note, summary: 'x',
               payload: { input: { rejeicao: { codigo: '225', mensagem: 'Falha no Schema XML' } } })
    assert Ai::FiscalNoteDoctor.analyzed?(note)

    note.update_columns(sefaz_status_code: '539', sefaz_message: 'Duplicidade')
    assert_not Ai::FiscalNoteDoctor.analyzed?(note)
  end
end
