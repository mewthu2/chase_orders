require 'test_helper'
require 'webmock/minitest'

class CepDiagnosisTest < ActiveSupport::TestCase
  SANTOS_STREET = [
    { cep: '11055-001', logradouro: 'Avenida Washington Luís', complemento: 'de 283 ao fim - lado ímpar', bairro: 'Boqueirão', unidade: '' },
    { cep: '11050-201', logradouro: 'Avenida Washington Luís', complemento: 'até 281 - lado ímpar', bairro: 'Vila Mathias', unidade: '' },
    { cep: '11050-200', logradouro: 'Avenida Washington Luís', complemento: 'até 280 - lado par', bairro: 'Vila Mathias', unidade: '' },
    { cep: '11055-000', logradouro: 'Avenida Washington Luís', complemento: 'de 282 ao fim - lado par', bairro: 'Gonzaga', unidade: '' }
  ].freeze

  def santos
    { cep: '11050000', logradouro: 'Avenida Washington Luís', numeroEndereco: '534', cidade: 'Santos', uf: 'SP' }
  end

  def stub_missing_cep(cep)
    stub_request(:get, "https://viacep.com.br/ws/#{cep}/json/").to_return(status: 200, body: { erro: 'true' }.to_json)
    stub_request(:get, "https://brasilapi.com.br/api/cep/v2/#{cep}").to_return(status: 404, body: '{}')
  end

  test 'CEP inexistente aponta o CEP certo pelo número da rua' do
    stub_missing_cep('11050000')
    stub_request(:get, %r{viacep\.com\.br/ws/SP/Santos/Washington}).to_return(status: 200, body: SANTOS_STREET.to_json)

    result = CepDiagnosis.call(santos)

    assert result.data_error
    assert_includes result.text, 'CEP 11050-000 não existe nos Correios (Santos/SP).'
    assert_includes result.text, '11055-000 (Gonzaga, de 282 ao fim - lado par)'
    assert_not_includes result.text, '11050-200'
    assert_includes result.text, 'Corrija o endereço da entrega no Tiny'
  end

  test 'faixa "de A/B a C/D" do ViaCEP' do
    stub_missing_cep('88140000')
    rows = [
      { cep: '88142-890', complemento: 'até 950/951', bairro: 'Sul do Rio' },
      { cep: '88142-360', complemento: 'de 3115/3116 ao fim', bairro: 'Sul do Rio' },
      { cep: '88142-740', complemento: 'de 952/953 a 3113/3114', bairro: 'Sul do Rio' }
    ]
    stub_request(:get, %r{viacep\.com\.br/ws/SC/}).to_return(status: 200, body: rows.to_json)

    result = CepDiagnosis.call(cep: '88140000', logradouro: 'Rua Sao Sebastiao', numeroEndereco: '4420', cidade: 'Santo Amaro da Imperatriz', uf: 'SC')

    assert_includes result.text, '88142-360'
    assert_not_includes result.text, '88142-740'
  end

  test 'rua não encontrada pede para conferir a cidade' do
    stub_missing_cep('88140000')
    stub_request(:get, %r{viacep\.com\.br/ws/SC/}).to_return(status: 200, body: '[]')

    result = CepDiagnosis.call(cep: '88140000', logradouro: 'Rua Sao Sebastiao', numeroEndereco: '4420', cidade: 'Florianópolis', uf: 'SC')

    assert result.data_error
    assert_includes result.text, 'confira também a cidade'
  end

  test 'vale o ViaCEP mesmo quando a BrasilAPI ainda guarda o CEP geral antigo' do
    stub_request(:get, 'https://viacep.com.br/ws/84300000/json/').to_return(status: 200, body: { erro: 'true' }.to_json)
    stub_request(:get, 'https://brasilapi.com.br/api/cep/v2/84300000').to_return(status: 200, body: { cep: '84300000' }.to_json)
    rows = [{ cep: '84300-047', complemento: '', bairro: 'Centro' }, { cep: '84302-020', complemento: '', bairro: 'Bom Pastor' }]
    stub_request(:get, %r{viacep\.com\.br/ws/PR/Tibagi/}).to_return(status: 200, body: rows.to_json)

    result = CepDiagnosis.call(cep: '84300000', logradouro: 'Rua Machadinho', numeroEndereco: '1717', bairro: 'Centro', cidade: 'Tibagi', uf: 'PR')

    assert result.data_error
    assert_includes result.text, 'CEP 84300-000 não existe nos Correios'
    assert_includes result.text, '84300-047 (Centro)'
    assert_not_includes result.text, '84302-020'
  end

  test 'rua de mesmo nome em outra região não vira sugestão' do
    stub_missing_cep('88140000')
    rows = [{ cep: '88015-560', complemento: '', bairro: 'Centro' }, { cep: '88032-685', complemento: '', bairro: 'Monte Verde' }]
    stub_request(:get, %r{viacep\.com\.br/ws/SC/}).to_return(status: 200, body: rows.to_json)

    result = CepDiagnosis.call(cep: '88140000', logradouro: 'Rua Sao Sebastiao', numeroEndereco: '4420', cidade: 'Florianópolis', uf: 'SC')

    assert_not_includes result.text, '88015-560'
    assert_includes result.text, 'confira também a cidade'
  end

  test 'CEP que existe não é erro de dado' do
    stub_request(:get, 'https://viacep.com.br/ws/01001000/json/').to_return(status: 200, body: { cep: '01001-000' }.to_json)

    result = CepDiagnosis.call(cep: '01001-000', logradouro: 'Praça da Sé', cidade: 'São Paulo', uf: 'SP')

    assert_not result.data_error
    assert_includes result.text, 'O CEP 01001-000 existe'
  end

  test 'CEP com menos de 8 números' do
    result = CepDiagnosis.call(cep: '8430', cidade: 'Tibagi', uf: 'PR')

    assert result.data_error
    assert_includes result.text, 'CEP "8430" inválido'
  end

  test 'sem resposta das APIs não inventa motivo' do
    stub_request(:get, %r{viacep\.com\.br}).to_timeout
    stub_request(:get, %r{brasilapi\.com\.br}).to_timeout

    assert_nil CepDiagnosis.call(santos)
  end
end
