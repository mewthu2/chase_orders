require 'test_helper'
require 'webmock/minitest'

class Correios::OrdersTest < ActiveSupport::TestCase
  def setup
    ENV['CORREIOS_ESTOQUE'] = 'https://correios-log.example.com/estoque/'
    ENV['CORREIOS_CARTAO_POSTAGEM'] = 'cartao-b2c'
    ENV['TOKEN_LOG_PRODUCTION'] = 'token-b2c'
    ENV['CORREIOS_CARTAO_POSTAGEM_2'] = 'cartao-b2b'
    ENV['TOKEN_LOG_PRODUCTION2'] = 'token-b2b'
  end

  test 'get_stock authenticates with the B2C card and token by default' do
    stub_request(:get, 'https://correios-log.example.com/estoque/SKU1/estoque')
      .with(headers: {
        'numeroCartaoPostagem' => 'cartao-b2c',
        'Authorization' => "Basic #{Base64.strict_encode64('token-b2c')}"
      })
      .to_return(status: 200, body: { disponivel: 10 }.to_json)

    response = Correios::Orders.get_stock('SKU1')
    assert_equal 200, response.code
  end

  test 'get_stock authenticates with the B2B card and token when from_tiny2 is true' do
    stub_request(:get, 'https://correios-log.example.com/estoque/SKU1/estoque')
      .with(headers: {
        'numeroCartaoPostagem' => 'cartao-b2b',
        'Authorization' => "Basic #{Base64.strict_encode64('token-b2b')}"
      })
      .to_return(status: 200, body: { disponivel: 10 }.to_json)

    response = Correios::Orders.get_stock('SKU1', from_tiny2: true)
    assert_equal 200, response.code
  end

  def build_params(numero)
    {
      invoice: '919929089', numero_ecommerce: '69349', data_pedido: '19/09/2026', valor: '50.00',
      nome: 'Adriana Braul Romano', endereco: 'Avenida Manoel Casanova', numero: numero,
      complemento: 'Parque Santa Rosa, Suzano', bairro: 'Parque Santa Rosa', cep: '08664000',
      cidade: 'Suzano', uf: 'SP', fone: '11942457648', email: 'a@example.com',
      cpf_cnpj: '14365897896', pedido_id: '919929089', forma_envio: '39888',
      itens: [{ codigo: 'LEG-1659-M', quantidade: '1' }]
    }
  end

  def body_sent_for(params)
    ENV['CORREIOS_COD_ARMAZEM'] = '1'
    ENV['CORREIOS_CNPJ_TRANSPORTADORA'] = '123'
    ENV['CORREIOS_CRIAR_PEDIDO'] = 'https://correios-log.example.com/pedidos'

    sent = nil
    stub_request(:post, 'https://correios-log.example.com/pedidos').to_return do |request|
      sent = JSON.parse(request.body)
      { status: 400, body: 'x' }
    end

    Correios::Orders.create_orders(params, Attempt.create!(kinds: :create_correios_order_tiny2, tiny_order_id: 919_929_089))
    sent
  end

  test 'hand delivery goes as an additional service on top of SEDEX' do
    ENV['CORREIOS_CARTAO_POSTAGEM_2'] = 'card2'
    ENV['TOKEN_LOG_PRODUCTION2'] = 'token2'
    body = body_sent_for(build_params('1').merge(mao_propria: true))

    assert_equal '39888', body['codigoservico']
    assert_equal %w[019 002], body['servicosAdicionais']
    assert_equal '123', body['cnpjTransportadora']
    assert_equal '50,00', body['valordeclarado']
    assert_equal '19/09/2026', body['dataSolicitacao']
  end

  test 'B2C transfers go by the 74926 service with Chase as the carrier and no additional service' do
    ENV['CORREIOS_CARTAO_POSTAGEM_2'] = 'card2'
    ENV['TOKEN_LOG_PRODUCTION2'] = 'token2'
    body = body_sent_for(build_params('1').merge(forma_envio: '74926', cnpj_transportadora: '25405327000336'))

    assert_equal '74926', body['codigoservico']
    assert_equal [], body['servicosAdicionais']
    assert_equal '', body['valordeclarado']
    assert_equal '25405327000336', body['cnpjTransportadora']
    assert_match(/ 08:00:00\z/, body['dataSolicitacao'])
  end

  test 'orders without hand delivery keep only the declared value additional service' do
    ENV['CORREIOS_CARTAO_POSTAGEM_2'] = 'card2'
    ENV['TOKEN_LOG_PRODUCTION2'] = 'token2'
    body = body_sent_for(build_params('1'))

    assert_equal %w[019], body['servicosAdicionais']
  end

  test 'SEDEX 12 goes with the SEDEX declared value additional service' do
    ENV['CORREIOS_CARTAO_POSTAGEM_2'] = 'card2'
    ENV['TOKEN_LOG_PRODUCTION2'] = 'token2'
    body = body_sent_for(build_params('1').merge(forma_envio: '06599'))

    assert_equal '06599', body['codigoservico']
    assert_equal %w[019], body['servicosAdicionais']
  end

  def destinatario_sent_for(numero, **options)
    ENV['CORREIOS_COD_ARMAZEM'] = '1'
    ENV['CORREIOS_CNPJ_TRANSPORTADORA'] = '123'
    ENV['CORREIOS_CRIAR_PEDIDO'] = 'https://correios-log.example.com/pedidos'

    sent = nil
    stub_request(:post, 'https://correios-log.example.com/pedidos').to_return do |request|
      sent = JSON.parse(request.body)
      { status: 400, body: 'x' }
    end

    attempt = Attempt.create!(kinds: :create_correios_order, tiny_order_id: 919_929_089)
    Correios::Orders.create_orders(build_params(numero), attempt, **options)
    sent['destinatario']
  end

  def numero_endereco_sent_for(numero)
    destinatario_sent_for(numero)['numeroEndereco']
  end

  test 'create_orders sends the client name as recipient by default' do
    assert_equal 'Adriana Braul Romano', destinatario_sent_for('1')['nome']
  end

  test 'create_orders replaces the recipient name when recipient_name is given' do
    assert_equal 'TRANSFERENCIA B2B PARA B2C', destinatario_sent_for('1', recipient_name: 'TRANSFERENCIA B2B PARA B2C')['nome']
  end

  test 'create_orders keeps only digits of numero when text is mixed in' do
    assert_equal '1360', numero_endereco_sent_for('1360 parque santa')
  end

  test 'create_orders limits numero to 6 digits' do
    assert_equal '123456', numero_endereco_sent_for('123456789')
  end

  test 'create_orders falls back to S/N when numero has no digits' do
    assert_equal 'S/N', numero_endereco_sent_for('s/n')
    assert_equal 'S/N', numero_endereco_sent_for('')
  end

  test 'order_id_from reads the Correios id but treats id 0 (stock shortage) as not created' do
    assert_equal '25326220', Correios::Orders.order_id_from('/efulfillment/v1/pedidos/25326220')
    assert_equal '25241307', Correios::Orders.order_id_from('Pedido já Cadastrado: Número do pedido: 1 (ID do pedido: 25241307 URI: /efulfillment/v1/pedidos/25241307 )')
    assert_nil Correios::Orders.order_id_from('Pedido já Cadastrado: Número do pedido: 920192831 (ID do pedido: 0 URI: /efulfillment/v1/pedidos/0 )')
    assert_nil Correios::Orders.order_id_from(nil)
  end

  test 'creation answered with "Pedido já Cadastrado" and id 0 stays failed, without a Correios id' do
    ENV['CORREIOS_COD_ARMAZEM'] = '1'
    ENV['CORREIOS_CNPJ_TRANSPORTADORA'] = '123'
    ENV['CORREIOS_CRIAR_PEDIDO'] = 'https://correios-log.example.com/pedidos'
    body = { statusCode: '200', mensagem: 'Pedido já Cadastrado: Número do pedido: 919929089 (ID do pedido: 0 URI: /efulfillment/v1/pedidos/0 )' }
    stub_request(:post, 'https://correios-log.example.com/pedidos').to_return(status: 200, body: body.to_json)

    attempt = Attempt.create!(kinds: :create_correios_order, tiny_order_id: 919_929_089)
    Correios::Orders.create_orders(build_params('1'), attempt)

    assert_equal 'fail', attempt.reload.status
    assert_nil attempt.order_correios_id
  end

  test 'empty 400 from Correios records the CEP problem as a data error' do
    ENV['CORREIOS_COD_ARMAZEM'] = '1'
    ENV['CORREIOS_CNPJ_TRANSPORTADORA'] = '123'
    ENV['CORREIOS_CRIAR_PEDIDO'] = 'https://correios-log.example.com/pedidos'
    stub_request(:post, 'https://correios-log.example.com/pedidos').to_return(status: 400, body: '')
    stub_request(:get, 'https://viacep.com.br/ws/08664000/json/').to_return(status: 200, body: { erro: 'true' }.to_json)
    stub_request(:get, 'https://brasilapi.com.br/api/cep/v2/08664000').to_return(status: 404, body: '{}')
    stub_request(:get, %r{viacep\.com\.br/ws/SP/Suzano/}).to_return(status: 200, body: '[]')

    attempt = Attempt.create!(kinds: :create_correios_order, tiny_order_id: 919_929_089)
    Correios::Orders.create_orders(build_params('1'), attempt)

    attempt.reload
    assert_equal 'error', attempt.status
    assert_equal 'Erro 400 - Bad Request', attempt.error
    assert_includes attempt.message, 'CEP 08664-000 não existe nos Correios (Suzano/SP).'
  end

  test 'the next creation run does not turn a "Pedido já Cadastrado" with id 0 into success' do
    Attempt.create!(kinds: :create_correios_order, tiny_order_id: 919_929_089, status: :fail,
                    message: 'Pedido já Cadastrado: Número do pedido: 919929089 (ID do pedido: 0 URI: /efulfillment/v1/pedidos/0 )')
    job = CreateCorreiosLogOrdersJob.new
    retried = false
    job.stub(:create_one_log_order, ->(_order) { retried = true }) do
      job.process_order({ pedido: { id: '919929089' } })
    end

    assert retried, 'deveria tentar criar de novo'
    assert_not Attempt.where(kinds: :create_correios_order, tiny_order_id: 919_929_089, status: :success).exists?
  end
end
