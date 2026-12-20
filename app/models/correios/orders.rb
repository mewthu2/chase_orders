module Correios::Orders
  module_function

  MAX_LOG_SIZE = 100
  # Serviço adicional de mão própria: vai junto do serviço de postagem (params[:mao_propria]).
  MAO_PROPRIA = '002'.freeze

  # Número do pedido nos Correios lido da resposta ("/pedidos/123", "ID do pedido: 123" ou "ID: 123").
  # Quando falta estoque, os Correios guardam o pedido com ID 0 e respondem "Pedido já Cadastrado (ID do pedido: 0)"
  # nas tentativas seguintes: 0 não é pedido criado, então devolve nil e o pedido segue travado.
  def order_id_from(text)
    text = text.to_s
    id = text[%r{pedidos/(\d+)}, 1] || text[/ID do pedido: (\d+)/, 1] || text[/ID: (\d+)/, 1]
    id if id.to_i.positive?
  end

  def truncate_value(attempt, key, value)
    v = value.to_s
    column = attempt.class.columns_hash[key.to_s]
    return v if column&.type == :text

    v.length > MAX_LOG_SIZE ? v[0...MAX_LOG_SIZE] : v
  end

  def safe_update(attempt, data)
    data.each do |k, v|
      data[k] = truncate_value(attempt, k, v)
    end
    attempt.update(data)
  rescue ActiveRecord::ValueTooLong
    attempt.update(error: "Valor grande demais para #{data.keys.join(', ')}", status: :error)
  end

  # recipient_name substitui só o nome do destinatário enviado aos Correios (params[:nome] fica intacto).
  def create_orders(params, attempt, recipient_name: nil)
    is_transportadora = params[:cnpj_transportadora].present?
    # Log02 (conta 2 do Correios): pedidos do Tiny 2 e os feitos no Honey.
    from_tiny2 = %w[create_correios_order_tiny2 create_correios_order_honey].include?(attempt.kinds)

    authentication = {
      'numeroCartaoPostagem' => from_tiny2 ? ENV.fetch('CORREIOS_CARTAO_POSTAGEM_2') : ENV.fetch('CORREIOS_CARTAO_POSTAGEM'),
      'Content-Type' => 'application/json',
      'Authorization' => "Basic #{Base64.strict_encode64(from_tiny2 ? ENV.fetch('TOKEN_LOG_PRODUCTION2') : ENV.fetch('TOKEN_LOG_PRODUCTION'))}"
    }

    correios_cod_armazem = ENV.fetch('CORREIOS_COD_ARMAZEM')
    correios_cartao_postagem = from_tiny2 ? ENV.fetch('CORREIOS_CARTAO_POSTAGEM_2') : ENV.fetch('CORREIOS_CARTAO_POSTAGEM')
    correios_cnpj_transportadora = is_transportadora ? params[:cnpj_transportadora] : ENV.fetch('CORREIOS_CNPJ_TRANSPORTADORA')
    fone = params[:fone].present? ? params[:fone] : ''

    # O serviço 74926 (transportadora) exige data+hora e não aceita
    # o adicional de Valor Declarado (064), diferente dos serviços diretos dos Correios
    servico_74926 = is_transportadora || params[:forma_envio] == '74926'
    data_solicitacao = servico_74926 ? "#{params[:data_pedido]} 08:00:00" : params[:data_pedido]
    valor_declarado = servico_74926 ? '' : params[:valor].gsub('.', ',')
    # Valor declarado: 019 na família SEDEX (SEDEX, SEDEX Hoje, SEDEX 12) e 064 no PAC. Com o 064 o SEDEX 12
    # volta 400 "Erro ao consultar disponibilidade."
    servicos_adicionais = if ['39888', '06602', '06599'].include?(params[:forma_envio])
                            ['019']
                          elsif params[:forma_envio] == '74926'
                            []
                          else
                            ['064']
                          end
    servicos_adicionais += [MAO_PROPRIA] if params[:mao_propria]

    body = {
      codigoArmazem: correios_cod_armazem,
      numero: params[:invoice],
      dataSolicitacao: data_solicitacao,
      valordeclarado: valor_declarado,
      cartaoPostagem: correios_cartao_postagem,
      codigoservico: params[:forma_envio],
      numeroPLP: '',
      numeroSerie: '1',
      cnpjTransportadora: correios_cnpj_transportadora,
      servicosAdicionais: servicos_adicionais,
      destinatario: {
        nome: recipient_name.presence || params[:nome],
        logradouro: params[:endereco],
        numeroEndereco: params[:numero].to_s.gsub(/\D/, '').first(6).presence || 'S/N',
        complemento: params[:complemento].to_s.first(60),
        bairro: params[:bairro],
        cep: params[:cep],
        cidade: params[:cidade],
        uf: params[:uf],
        ddd: fone.to_s.gsub(/\D/, '')[0, 2],
        telefone: fone.to_s.gsub(/\D/, '')[2..],
        email: params[:email],
        cpf: params[:cpf_cnpj].length <= 11 ? params[:cpf_cnpj] : '',
        cnpj: params[:cpf_cnpj].length > 11 ? params[:cpf_cnpj].gsub('/', '') : ''
      },
      itensPedido: params[:itens]
    }

    # O JSON exatamente como vai ao Correios (antes ficava o Hash do Ruby), para conferir e reenviar à mão.
    safe_update(attempt, requisition: JSON.pretty_generate(body))

    begin
      request = HTTParty.post(
        ENV.fetch('CORREIOS_CRIAR_PEDIDO'),
        headers: authentication,
        body: body.to_json,
        format: :plain
      )
    rescue StandardError => e
      safe_update(attempt, error: e.message, status: :error)
      return
    end

    if request.code == 400
      # 400 com corpo vazio: os Correios não dizem o motivo (quase sempre CEP inexistente). O motivo
      # descoberto vai para "message", que é o que as telas mostram; CEP errado vira erro de dado.
      diagnosis = CepDiagnosis.call(body[:destinatario]) if request.body.to_s.strip.empty?
      safe_update(
        attempt,
        error: 'Erro 400 - Bad Request',
        status_code: request.code,
        message: diagnosis&.text || request.body,
        status: diagnosis&.data_error ? :error : :fail
      )
      return
    end

    if request.present? && request.body.force_encoding('UTF-8').include?('Pedido já Cadastrado')
      @request = JSON.parse(request.body) rescue { 'mensagem' => request.body }
    else
      begin
        @request = JSON.parse(request.body)
      rescue JSON::ParserError
        @request = { 'mensagem' => request.body }
      end
    end

    created_id = order_id_from(@request['mensagem'])
    if @request['mensagem'].to_s.include?('/efulfillment/v1/pedidos/') && created_id
      safe_update(
        attempt,
        message: @request,
        status: :success,
        order_correios_id: created_id
      )
    end

    return if attempt.status == 'success'

    if @request.present?
      safe_update(
        attempt,
        status_code: @request['statusCode'],
        message: @request,
        exception: @request['excecao'],
        classification: @request['classificacao'],
        cause: @request['causa'],
        url: @request['url'],
        user: @request['user']
      )

      if @request['statusCode'] == '200' && created_id
        safe_update(attempt, status: :success, status_code: 200, order_correios_id: created_id)
      elsif @request['mensagem'].to_s.include?('Pedido já Cadastrado') && created_id
        safe_update(attempt, status: :success, order_correios_id: created_id)
      else
        safe_update(attempt, status: :fail)
      end
    else
      safe_update(attempt, status: :error, error: 'Requisição vazia') unless attempt.order_correios_id.present?
    end
  end

  def get_tracking(order_correios_id, from_tiny2: false)
    authentication = {
      'numeroCartaoPostagem' => from_tiny2 ? ENV.fetch('CORREIOS_CARTAO_POSTAGEM_2') : ENV.fetch('CORREIOS_CARTAO_POSTAGEM'),
      'Content-Type' => 'application/json',
      'Authorization' => "Basic #{Base64.strict_encode64(from_tiny2 ? ENV.fetch('TOKEN_LOG_PRODUCTION2') : ENV.fetch('TOKEN_LOG_PRODUCTION'))}"
    }

    begin
      HTTParty.get(ENV.fetch('CORREIOS_OBTER_PEDIDO') + order_correios_id.to_s, headers: authentication)
    rescue StandardError => e
      safe_update(attempt, error: e.message, status: :error)
    end
  end

  def get_stock(item_code, from_tiny2: false, timeout: nil)
    authentication = {
      'numeroCartaoPostagem' => from_tiny2 ? ENV.fetch('CORREIOS_CARTAO_POSTAGEM_2') : ENV.fetch('CORREIOS_CARTAO_POSTAGEM'),
      'Content-Type' => 'application/json',
      'Authorization' => "Basic #{Base64.strict_encode64(from_tiny2 ? ENV.fetch('TOKEN_LOG_PRODUCTION2') : ENV.fetch('TOKEN_LOG_PRODUCTION'))}"
    }

    options = { headers: authentication }
    options[:timeout] = timeout if timeout
    HTTParty.get("#{ENV.fetch('CORREIOS_ESTOQUE')}#{item_code}/estoque", options)
  end
end
