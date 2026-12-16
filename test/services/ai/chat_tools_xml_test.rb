require 'test_helper'
require 'webmock/minitest'

class Ai::ChatToolsXmlTest < ActiveSupport::TestCase
  KEY = '31261225405327000355550010000158791000158790'.freeze

  def setup
    @user = User.create!(name: 'Admin XML', email: 'admin_xml@example.com', password: 'password123')
    client = Client.create!(responsible_name: 'Cliente XML', registration: '25.405.327/0001-74')
    @order = B2bOrder.new(kind: :sale, user: @user, status: :dados_incompletos, client:)
    @order.b2b_order_items.build(sku: 'SKU1', name: 'Produto', quantity: 2, price: 10)
    @order.save!
    @company = Company.create!(legal_name: 'Empresa XML', cnpj: '11222333000181', tax_regime: 1, street: 'Rua A', number: '1',
                               neighbourhood: 'Centro', city: 'BH', city_ibge_code: '3106200', state: 'MG', zip: '30000000')
    @tools = Ai::ChatTools.new
  end

  def note(status, number, xml)
    n = FiscalNote.create!(company: @company, b2b_order: @order, number:, series: 1, status:, access_key: (KEY if status == :autorizada))
    n.xml.attach(io: StringIO.new(xml), filename: "n#{number}.xml", content_type: 'application/xml') if xml
    n
  end

  test 'atacado: anexa o XML da nota autorizada do pedido' do
    note(:autorizada, 15_879, '<nfeProc>autorizada</nfeProc>')
    note(:rejeitada, 15_880, '<NFe>rejeitada</NFe>')

    result = JSON.parse(@tools.call('obter_xml_nota', { 'tipo' => 'atacado', 'referencia' => "##{@order.id}" }))

    assert result['ok']
    assert_equal 15_879, result['nota']
    assert_equal "NFe#{KEY}.xml", result['arquivo']
    file = @tools.files.sole
    assert_equal '<nfeProc>autorizada</nfeProc>', file[:io].read
    assert_equal 'application/xml', file[:content_type]
  end

  test 'atacado sem nota com XML devolve o erro, sem anexo' do
    note(:rascunho, 15_881, nil)

    result = JSON.parse(@tools.call('obter_xml_nota', { 'tipo' => 'atacado', 'referencia' => @order.id.to_s }))

    assert_includes result['erro'], 'não tem nota com XML'
    assert_empty @tools.files
  end

  test 'site: busca o XML da nota no Tiny pelo id do pedido' do
    ENV['TOKEN_TINY3_PRODUCTION'] ||= 'tiny-test'
    ENV['OBTER_XML_NOTA_FISCAL'] ||= 'https://api.tiny.com.br/api2/nota.fiscal.obter.xml.php'
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 921_238_390, id_nota_fiscal: 921_238_391)
    stub_request(:get, /nota\.fiscal\.obter\.xml/).to_return(
      status: 200, body: %(<retorno><status>OK</status><xml_nfe><nfeProc><NFe><infNFe Id="NFe#{KEY}"/></NFe></nfeProc></xml_nfe></retorno>)
    )

    result = JSON.parse(@tools.call('obter_xml_nota', { 'tipo' => 'site', 'referencia' => '921238390' }))

    assert_equal "NFe#{KEY}.xml", result['arquivo']
    assert_equal 921_238_391, result['id_nota_tiny']
    assert_includes @tools.files.sole[:io].read, %(Id="NFe#{KEY}")
    assert_requested(:get, /nota\.fiscal\.obter\.xml.*id=921238391/)
  end
end
