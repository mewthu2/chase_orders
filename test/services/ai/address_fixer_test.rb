require 'test_helper'
require 'webmock/minitest'

class Ai::AddressFixerTest < ActiveSupport::TestCase
  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze
  SANTOS_STREET = [
    { cep: '11050-200', logradouro: 'Avenida Washington Luís', complemento: 'até 280 - lado par', bairro: 'Vila Mathias', localidade: 'Santos', uf: 'SP', unidade: '' },
    { cep: '11055-000', logradouro: 'Avenida Washington Luís', complemento: 'de 282 ao fim - lado par', bairro: 'Gonzaga', localidade: 'Santos', uf: 'SP', unidade: '' }
  ].freeze

  def setup
    WebMock.reset_executed_requests!
    AiRule.import_docs!
    @env = ENV['OPENAI_API_KEY']
    ENV['OPENAI_API_KEY'] = 'sk-test'
    @attempt = Attempt.create!(kinds: :create_correios_order, tiny_order_id: 920_980_787, status: :error, error: 'Erro 400 - Bad Request',
                               message: 'CEP 11050-000 não existe nos Correios (Santos/SP). CEP provável para Avenida Washington Luís, 534: 11055-000 (Gonzaga).')
    @address = { endereco: 'Avenida Washington Luís', numero: '534', complemento: 'ap 12', bairro: 'Gonzaga', cep: '11050-000', cidade: 'Santos', uf: 'SP' }
    stub_request(:get, %r{viacep\.com\.br/ws/SP/Santos/Washington}).to_return(status: 200, body: SANTOS_STREET.to_json)
    stub_request(:get, 'https://viacep.com.br/ws/11055000/json/').to_return(status: 200, body: SANTOS_STREET.last.to_json)
  end

  def teardown
    @env ? ENV['OPENAI_API_KEY'] = @env : ENV.delete('OPENAI_API_KEY')
  end

  def openai_answers(answer)
    body = { choices: [{ message: { content: answer.to_json } }] }
    stub_request(:post, OPENAI).to_return(status: 200, body: body.to_json)
  end

  test 'grava o CEP escolhido pela IA quando ele é da rua e da cidade do pedido' do
    openai_answers(action: 'corrigir', cep: '11055-000', confidence: 0.95, reason: '534 é par e passa de 282.')

    Ai::AddressFixer.call(@attempt, @address)

    correction = AddressCorrection.for(920_980_787)
    assert_equal '11055000', correction.cep
    assert_nil correction.bairro # o bairro já era Gonzaga: não muda
    fix = AiFix.last
    assert_equal %w[endereco aplicada], [fix.kind, fix.status]
    assert_equal [{ 'campo' => 'cep', 'antes' => '11050-000', 'depois' => '11055000' }], fix.field_changes
  end

  test 'CEP que não está entre os da rua é recusado, mesmo que a IA mande corrigir' do
    openai_answers(action: 'corrigir', cep: '01001-000', confidence: 0.99, reason: 'inventado')

    Ai::AddressFixer.call(@attempt, @address)

    assert_nil AddressCorrection.for(920_980_787)
    assert_equal 'sem_alteracao', AiFix.last.status
  end

  test 'não mexe em CEP que alguém corrigiu à mão e não repete o pedido na varredura' do
    AddressCorrection.create!(tiny_order_id: '920980787', cep: '11055001')

    assert_empty Ai::AddressFixer.pending
  end

  test 'a varredura pega só o último erro de CEP de pedido ainda não criado' do
    Attempt.create!(kinds: :create_correios_order, tiny_order_id: 1, status: :error, message: 'CEP 84300-000 não existe nos Correios (Tibagi/PR).')
    Attempt.create!(kinds: :create_correios_order, tiny_order_id: 1, status: :success)
    Attempt.create!(kinds: :create_correios_order, tiny_order_id: 2, status: :fail, message: 'Produto(s) informado(s) não existe(m) no estoque: LEG-1-P')

    assert_equal [920_980_787], Ai::AddressFixer.pending.map(&:tiny_order_id)
  end
end
