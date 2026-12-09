require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'

class Ai::ChatActionsTest < ActiveSupport::TestCase
  def setup
    @user = User.create!(name: 'Henrique Poder', email: 'poder@example.com', password: 'password123', ai_super_powers: true)
    @actions = Ai::ChatActions.new(@user)
  end

  def run_action(name, args) = JSON.parse(@actions.call(name, args))

  test 'sem superpoderes não faz nada e registra a recusa' do
    @user.update!(ai_super_powers: false)
    out = run_action('gravar_ncm', 'sku_ou_modelo' => 'TAI-1435', 'ncm' => '61046200')
    assert_match 'não tem superpoderes', out['erro']
    log = AiChatAction.last
    assert_not log.ok
    assert_equal 'gravar_ncm', log.tool
  end

  test 'corrige o endereço do pedido no Honey conferindo o CEP e registra quem pediu' do
    stub_request(:get, %r{viacep.com.br/ws/88010000/json})
      .to_return(status: 200, headers: { 'Content-Type' => 'application/json' },
                 body: { cep: '88010-000', logradouro: 'Rua X', bairro: 'Centro', localidade: 'Florianópolis', uf: 'SC', ibge: '4205407' }.to_json)
    out = run_action('corrigir_endereco_pedido', 'referencia' => '921103580', 'bairro' => 'Centro', 'cep' => '88010-000')

    assert_match 'corrigido', out['feito']
    c = AddressCorrection.for('921103580')
    assert_equal %w[Centro 88010000 Florianópolis SC], [c.bairro, c.cep, c.cidade, c.uf]
    log = AiChatAction.last
    assert log.ok
    assert_equal [@user, '921103580'], [log.user, log.tiny_order_id]
  end

  test 'liberar a nota corrigida tira da espera e emite de novo no Tiny' do
    AddressCorrection.create!(tiny_order_id: '921103580', bairro: 'Centro').hold!('O campo "Bairro" não foi preenchido')
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 921_103_580, order_correios_id: 25_520_872, id_nota_fiscal: '555')
    ok = Struct.new(:code, :body).new(200, '<retorno><status>OK</status></retorno>')

    out = Tiny::Invoices.stub(:invoice_emition, ->(*) { ok }) do
      run_action('liberar_nota_corrigida_no_tiny', 'referencia' => '25520872')
    end
    assert_match 'Nota emitida', out['feito']
    assert_not AddressCorrection.for('921103580').awaiting_tiny_fix?
    assert Attempt.where(kinds: :emission_invoice, status: :success, tiny_order_id: 921_103_580).exists?
  end

  test 'não cria de novo no Correios pedido já criado, e não envia XML sem nota emitida' do
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 921_103_580, order_correios_id: 25_520_872)
    assert_match 'já foi criado', run_action('criar_pedido_correios', 'referencia' => '921103580')['erro']
    assert_match 'emita a nota', run_action('enviar_xml_correios', 'referencia' => '921103580')['erro']
  end

  test 'grava NCM só nos SKUs vazios do modelo' do
    Product.create!(sku: 'TAI-1435-P')
    Product.create!(sku: 'TAI-1435-M', ncm: '61046300')
    out = run_action('gravar_ncm', 'sku_ou_modelo' => 'tai-1435', 'ncm' => '6104.62.00')
    assert_match '1 SKU', out['feito']
    assert_equal %w[61046300 61046200], Product.where(sku: %w[TAI-1435-M TAI-1435-P]).order(:sku).pluck(:ncm)
  end

  test 'ensina uma regra ao agente' do
    out = run_action('ensinar_regra', 'titulo' => 'Bairro vazio', 'texto' => 'Use o bairro do ViaCEP.', 'area' => 'endereco')
    assert_match 'gravada', out['feito']
    assert_equal %w[equipe endereco], AiRule.last.then { |r| [r.source, r.areas] }
  end
end
