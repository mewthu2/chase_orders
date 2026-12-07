require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'
require_relative '../../support/nfe_test_certificate'

class Ai::FiscalNoteDoctorTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze

  def setup
    WebMock.reset_executed_requests!
    AiRule.import_docs!
    @env = ENV['OPENAI_API_KEY']
    ENV['OPENAI_API_KEY'] = 'sk-test'
    user = User.create!(name: 'Doutor', email: 'doutor@example.com', password: 'password123')
    file = Tempfile.new(['cert', '.pfx'], binmode: true)
    file.write(NfeTestCertificate.pfx)
    file.rewind
    @company = Company.create!(legal_name: 'Empresa Emissora Ltda', cnpj: '11.222.333/0001-81', state_registration: '123456789', tax_regime: 1,
                               street: 'Rua A', number: '10', neighbourhood: 'Centro', city: 'Belo Horizonte', city_ibge_code: '3106200',
                               state: 'MG', zip: '30000-000', certificate_file: Rack::Test::UploadedFile.new(file.path, 'application/x-pkcs12'),
                               certificate_password: 'senha123')
    nature = @company.operation_natures.create!(description: 'Venda', kind: :sale, cfop: '?102', final_consumer: false,
                                                icms_situation: '102', pis_cst: '49', cofins_cst: '49')
    @client = Client.create!(responsible_name: 'Fulano', business_name: 'Cliente Ltda', registration: '25.405.327/0001-74',
                             state_registration: '111.222.333', ie_indicator: 1, street: 'Rua B', number: '20', neighbourhood: 'Bairro',
                             city: 'Belo Horizonte', state: 'MG', zip: '31000-000', city_ibge_code: '3106200')
    Product.create!(sku: 'TOP-1-P', shopify_product_name: 'Top', ncm: '61143000')
    Product.create!(sku: 'LEG-2-P', shopify_product_name: 'Legging', ncm: '99999999')
    order = B2bOrder.new(kind: :sale, user: user, client: @client)
    [['TOP-1-P', 1, 10], ['LEG-2-P', 1, 20]].each { |sku, q, price| order.b2b_order_items.build(sku: sku, name: sku, quantity: q, price: price, discount: 0) }
    order.save!
    @note = Nfe::Generator.call(order: order, company: @company, nature: nature, environment: 'producao')
    @note.update_columns(status: FiscalNote.statuses[:rejeitada], sefaz_status_code: '778', sefaz_message: 'Rejeicao: Informado NCM inexistente [nItem:2]')
  end

  def teardown
    @env ? ENV['OPENAI_API_KEY'] = @env : ENV.delete('OPENAI_API_KEY')
  end

  def openai_answers(answer)
    stub_request(:post, OPENAI).to_return(status: 200, body: { choices: [{ message: { content: answer.to_json } }] }.to_json)
  end

  test 'NCM inexistente: troca o NCM do SKU da nota e limpa a IE, recusando ação sem base' do
    openai_answers(diagnosis: 'NCM 99999999 não existe; a legging é 61046300.', confidence: 0.9,
                   actions: [{ type: 'definir_ncm', sku: 'LEG-2-P', ncm: '61046300' },
                             { type: 'definir_ncm', sku: 'NAO-ESTA-NA-NOTA', ncm: '61046300' },
                             { type: 'definir_ncm', sku: 'TOP-1-P', ncm: '11111111' },
                             { type: 'limpar_ie', sku: '', ncm: '' }])

    Ai::FiscalNoteDoctor.call(@note)

    assert_equal '61046300', Product.find_by(sku: 'LEG-2-P').ncm
    assert_equal '61143000', Product.find_by(sku: 'TOP-1-P').ncm
    assert_equal '111222333', @client.reload.state_registration
    fix = AiFix.last
    assert_equal ['nota_fiscal', 'aplicada', 'FiscalNote', @note.id], [fix.kind, fix.status, fix.record_type, fix.record_id]
    assert_includes fix.summary, 'NCM do SKU LEG-2-P: 99999999 → 61046300.'
    assert_equal 2, fix.field_changes.size
    assert_requested(:post, OPENAI) { |req| req.body.include?('Informado NCM inexistente') && req.body.include?('LEG-2-P') }
  end

  test 'sem ação segura fica registrado o diagnóstico para alguém' do
    openai_answers(diagnosis: 'A IE do cliente não está cadastrada na SEFAZ: confirme a IE com o cliente.', confidence: 0.7, actions: [])

    Ai::FiscalNoteDoctor.call(@note)

    fix = AiFix.last
    assert_equal 'sem_alteracao', fix.status
    assert_includes fix.summary, 'confirme a IE com o cliente'
  end

  test 'a rejeição agenda a IA uma vez' do
    note = FiscalNote.find(@note.id)
    note.update!(status: :assinada)
    assert_enqueued_with(job: AiFiscalNoteDoctorJob, args: [note.id]) { note.update!(status: :rejeitada) }
  end
end
