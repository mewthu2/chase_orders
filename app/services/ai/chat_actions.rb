module Ai
  # Superpoderes do chat (usuário com ai_super_powers): ações que a IA executa quando a pessoa pede, além das
  # consultas do ChatTools. São as mesmas rotinas que a equipe roda pelas telas (corrigir o endereço, "Já corrigi
  # no Tiny", emitir a nota, criar o pedido no Correios, enviar o XML, buscar o rastreio, gravar NCM, mudar a
  # situação no Tiny, ensinar uma regra). Cada ação fica em AiChatAction, com quem pediu e o resultado.
  #
  # O que a API do Tiny não permite (excluir, alterar ou criar outra nota de um pedido) continua manual no Tiny.
  class ChatActions
    TINY_TOKEN = ChatTools::TINY_TOKEN
    ADDRESS_FIELDS = %w[cep endereco numero complemento bairro cidade uf].freeze
    TINY_SITUATIONS = %w[aberto aprovado preparando_envio faturado pronto_envio enviado entregue nao_entregue cancelado].freeze

    REF = { type: 'string', description: 'Pedido do site: número da Shopify (#5120), id do Tiny (921083189) ou id do Correios (25514418).' }.freeze

    DEFINITIONS = [
      { name: 'corrigir_endereco_pedido',
        description: 'Grava no Honey o endereço certo de um pedido do site (vale para a criação do pedido no Correios). ' \
                     'CEP é conferido no ViaCEP. Mande só os campos que mudam.',
        parameters: { type: 'object', additionalProperties: false, required: %w[referencia],
                      properties: { referencia: REF, **ADDRESS_FIELDS.to_h { |f| [f.to_sym, { type: 'string' }] } } } },
      { name: 'liberar_nota_corrigida_no_tiny',
        description: 'Mesmo que o botão "Já corrigi no Tiny": tira o pedido da espera da correção da nota e tenta emitir a nota de novo.',
        parameters: { type: 'object', additionalProperties: false, required: %w[referencia], properties: { referencia: REF } } },
      { name: 'emitir_nota_tiny',
        description: 'Manda emitir (autorizar na SEFAZ) a nota do pedido que já existe no Tiny e devolve o resultado.',
        parameters: { type: 'object', additionalProperties: false, required: %w[referencia], properties: { referencia: REF } } },
      { name: 'criar_pedido_correios',
        description: 'Cria agora o pedido do site no Correios Log (usa a correção de endereço do Honey, se houver). Não cria de novo se já foi criado.',
        parameters: { type: 'object', additionalProperties: false, required: %w[referencia], properties: { referencia: REF } } },
      { name: 'enviar_xml_correios',
        description: 'Envia agora o XML da nota do pedido ao Correios Log.',
        parameters: { type: 'object', additionalProperties: false, required: %w[referencia], properties: { referencia: REF } } },
      { name: 'buscar_rastreio',
        description: 'Busca agora o código de rastreio do pedido no Correios Log e grava no Honey (e no Tiny).',
        parameters: { type: 'object', additionalProperties: false, required: %w[referencia], properties: { referencia: REF } } },
      { name: 'alterar_situacao_pedido_tiny',
        description: 'Muda a situação do pedido no Tiny.',
        parameters: { type: 'object', additionalProperties: false, required: %w[referencia situacao],
                      properties: { referencia: REF, situacao: { type: 'string', enum: TINY_SITUATIONS } } } },
      { name: 'gravar_ncm',
        description: 'Grava o NCM (8 dígitos) nos SKUs de um modelo (ex.: TAI-1435 vale para TAI-1435-P, -M...) ou num SKU.',
        parameters: { type: 'object', additionalProperties: false, required: %w[sku_ou_modelo ncm],
                      properties: { sku_ou_modelo: { type: 'string' }, ncm: { type: 'string' },
                                    so_os_vazios: { type: 'boolean', description: 'true (padrão): só SKUs sem NCM; false: troca também os que já têm.' } } } },
      { name: 'ensinar_regra',
        description: 'Grava uma regra nova que o agente passa a seguir nas próximas rodadas (área: geral, ncm, endereco, nota_fiscal ou fila).',
        parameters: { type: 'object', additionalProperties: false, required: %w[titulo texto area],
                      properties: { titulo: { type: 'string' }, texto: { type: 'string' }, area: { type: 'string', enum: AiRule::AREAS.keys } } } }
    ].freeze

    NAMES = DEFINITIONS.map { |d| d[:name] }.freeze

    class Refused < StandardError; end

    def self.openai_tools = DEFINITIONS.map { |d| { type: 'function', function: d } }
    def self.action?(name) = NAMES.include?(name.to_s)

    def initialize(user, agent_key = 'completude')
      @user = user
      @agent_key = agent_key
    end

    # Executa a ação pedida pela IA, registra e devolve o JSON do resultado.
    def call(name, args)
      args = args.to_h.stringify_keys
      log = AiChatAction.new(user: @user, agent: @agent_key, tool: name, args:)
      raise Refused, 'Este usuário não tem superpoderes no chat.' unless @user.ai_super_powers?

      result = send(name, args)
      log.assign_attributes(ok: true, result: result.to_json, tiny_order_id: @tiny_order_id)
      result.to_json
    rescue Refused, ArgumentError, ActiveRecord::RecordInvalid => e
      fail_with(log, e.message)
    rescue StandardError => e
      fail_with(log, "#{e.class.name.demodulize}: #{e.message.truncate(240)}")
    ensure
      log&.save
    end

    private

    def fail_with(log, message)
      log.assign_attributes(ok: false, result: message, tiny_order_id: @tiny_order_id)
      { erro: message }.to_json
    end

    # ---- ações ----

    def corrigir_endereco_pedido(args)
      tiny_order_id = order!(args['referencia'])
      fields = args.slice(*ADDRESS_FIELDS).transform_values { |v| v.to_s.strip }.compact_blank
      raise ArgumentError, 'Diga qual campo do endereço corrigir.' if fields.empty?

      if fields['cep']
        fields['cep'] = fields['cep'].gsub(/\D/, '')
        raise ArgumentError, 'O CEP precisa ter 8 dígitos.' unless fields['cep'].size == 8

        found = Nfe::Ibge.lookup(fields['cep'])
        raise ArgumentError, "O CEP #{fields['cep']} não existe no ViaCEP." unless found

        fields['cidade'] ||= found[:city]
        fields['uf'] ||= found[:state]
      end
      fields['uf'] = fields['uf'].upcase if fields['uf']

      correction = AddressCorrection.find_or_initialize_by(tiny_order_id: tiny_order_id.to_s)
      before = correction.attributes.slice(*fields.keys)
      correction.update!(fields)
      held = correction.awaiting_tiny_fix?
      { feito: "Endereço do pedido Tiny #{tiny_order_id} corrigido no Honey.", antes: before.compact_blank, depois: fields,
        observacao: held ? 'A nota deste pedido já foi gerada no Tiny com o endereço antigo e está segurada: alguém precisa corrigir a nota no Tiny (a API não permite) e depois peça para liberar.' : 'A próxima criação no Correios já usa o endereço novo.' }
    end

    def liberar_nota_corrigida_no_tiny(args)
      tiny_order_id = order!(args['referencia'])
      correction = AddressCorrection.for(tiny_order_id)
      correction&.release! if correction&.awaiting_tiny_fix?
      att = invoice_source(tiny_order_id)
      return { feito: 'Pedido liberado da espera. Ainda não há nota no Tiny para emitir: a rotina tenta sozinha.' } unless att

      emission_result(InvoiceEmitionsJob.new.one_emission(att), correction&.reload)
    end

    def emitir_nota_tiny(args)
      tiny_order_id = order!(args['referencia'])
      att = invoice_source(tiny_order_id)
      raise Refused, "O pedido Tiny #{tiny_order_id} ainda não tem nota no Tiny (ou não foi criado no Correios)." unless att

      emission_result(InvoiceEmitionsJob.new.one_emission(att), AddressCorrection.for(tiny_order_id))
    end

    def criar_pedido_correios(args)
      tiny_order_id = order!(args['referencia'])
      done = Attempt.where(tiny_order_id:, kinds: :create_correios_order, status: :success).where.not(order_correios_id: nil).last
      raise Refused, "O pedido já foi criado no Correios (id #{done.order_correios_id})." if done

      order = Tiny::Orders.obtain_order(ENV.fetch(TINY_TOKEN), tiny_order_id)
      raise Refused, "Não achei o pedido #{tiny_order_id} no Tiny." unless order.is_a?(Hash) && order[:pedido]

      CreateCorreiosLogOrdersJob.new.create_one_log_order(order)
      attempt_result(tiny_order_id, :create_correios_order)
    end

    def enviar_xml_correios(args)
      tiny_order_id = order!(args['referencia'])
      att = Attempt.where(tiny_order_id:, kinds: :create_correios_order, status: :success).where.not(order_correios_id: nil).last
      raise Refused, 'O pedido ainda não foi criado no Correios.' unless att
      unless Attempt.where(order_correios_id: att.order_correios_id, kinds: :emission_invoice, status: :success).exists?
        raise Refused, 'A nota do pedido ainda não foi emitida: emita a nota antes de enviar o XML.'
      end

      SendXmlCorreiosLogJob.new.send_one_xml(att)
      attempt_result(tiny_order_id, :send_xml, correios_id: att.order_correios_id)
    end

    def buscar_rastreio(args)
      tiny_order_id = order!(args['referencia'])
      att = Attempt.where(tiny_order_id:, kinds: :send_xml, status: :success).last ||
            Attempt.where(kinds: :send_xml, status: :success, order_correios_id: correios_ids(tiny_order_id)).last
      raise Refused, 'O XML ainda não foi enviado ao Correios: o rastreio só sai depois disso.' unless att

      GetTrackingJob.new.get_one_tracking(att)
      attempt_result(tiny_order_id, :get_tracking, correios_id: att.order_correios_id)
    end

    def alterar_situacao_pedido_tiny(args)
      tiny_order_id = order!(args['referencia'])
      situacao = args['situacao'].to_s
      raise ArgumentError, "Situação inválida: #{situacao}." unless TINY_SITUATIONS.include?(situacao)

      retorno = Tiny::Orders.change_situation(tiny_order_id, situacao)
      ok = retorno.is_a?(Hash) && retorno[:status] == 'OK'
      raise Refused, "O Tiny recusou: #{retorno.to_json.truncate(300)}" unless ok

      { feito: "Pedido Tiny #{tiny_order_id} passou para \"#{situacao}\" no Tiny." }
    end

    def gravar_ncm(args)
      ncm = args['ncm'].to_s.gsub(/\D/, '')
      raise ArgumentError, 'O NCM precisa ter 8 dígitos.' unless ncm.match?(/\A\d{8}\z/)

      key = args['sku_ou_modelo'].to_s.strip.upcase
      raise ArgumentError, 'Informe o SKU ou o modelo.' if key.size < 3

      scope = Product.where('sku = :s OR sku LIKE :like', s: key, like: "#{Product.sanitize_sql_like(key)}-%")
      scope = scope.where(ncm: [nil, '']) unless args['so_os_vazios'] == false
      products = scope.to_a
      raise Refused, "Nenhum SKU de #{key} para gravar#{' (todos já têm NCM)' unless args['so_os_vazios'] == false}." if products.empty?

      before = products.to_h { |p| [p.sku, p.ncm.presence] }
      Product.where(id: products.map(&:id)).update_all(ncm:, updated_at: Time.current)
      { feito: "NCM #{ncm} gravado em #{products.size} SKU(s).", skus: before.map { |sku, old| { sku:, antes: old, depois: ncm } }.first(40) }
    end

    def ensinar_regra(args)
      rule = AiRule.create!(title: args['titulo'].to_s.strip.first(200), body: args['texto'].to_s.strip, areas: args['area'].presence || 'geral',
                            source: 'equipe', user: @user, position: 1_000)
      { feito: "Regra \"#{rule.title}\" gravada. O agente segue a partir da próxima rodada.", id: rule.id }
    end

    # ---- apoio ----

    # Id do pedido no Tiny a partir do que a pessoa escreveu (Shopify, Tiny ou Correios).
    def order!(reference)
      digits = reference.to_s.gsub(/\D/, '')
      raise ArgumentError, 'Informe o número do pedido.' if digits.empty?

      id = if digits.size == 9 then digits.to_i
           elsif digits.size == 8 && digits.start_with?('2')
             Attempt.where(order_correios_id: digits.to_i).where.not(tiny_order_id: nil).pick(:tiny_order_id)
           end
      id ||= from_shopify_number(digits)
      raise Refused, "Não achei o pedido #{reference}." unless id

      @tiny_order_id = id.to_s
      id.to_i
    end

    def from_shopify_number(digits)
      tools = ChatTools.new
      shopify = tools.shopify_order("name:##{digits}")
      id = Order.where(shopify_order_id: shopify['legacyResourceId'].to_s).pick(:tiny_order_id) if shopify
      id || tools.tiny_search(numeroEcommerce: digits) || tools.tiny_search(numero: digits)
    end

    def correios_ids(tiny_order_id) = Attempt.where(tiny_order_id:).where.not(order_correios_id: nil).distinct.pluck(:order_correios_id)

    # A tentativa que leva a nota do pedido (a criação no Correios guarda o id da nota do Tiny).
    def invoice_source(tiny_order_id)
      Attempt.where(tiny_order_id:, kinds: :create_correios_order, status: :success).where.not(id_nota_fiscal: nil).last ||
        Attempt.where(tiny_order_id:).where.not(id_nota_fiscal: nil).where.not(order_correios_id: nil).last
    end

    def emission_result(attempt, correction)
      if attempt.success?
        { feito: 'Nota emitida (autorizada) no Tiny.', nota: attempt.id_nota_fiscal }
      elsif correction&.awaiting_tiny_fix?
        { nao_emitiu: "O Tiny recusou o endereço da nota: #{attempt.message}", o_que_fazer: correction.fix_instructions }
      else
        { nao_emitiu: "O Tiny recusou a nota: #{attempt.message.presence || attempt.error.presence || 'motivo não informado'}" }
      end
    end

    def attempt_result(tiny_order_id, kind, correios_id: nil)
      scope = Attempt.where(kinds: kind)
      scope = correios_id ? scope.where(order_correios_id: correios_id).or(scope.where(tiny_order_id:)) : scope.where(tiny_order_id:)
      a = scope.order(:id).last
      return { feito: 'Rodou, mas a rotina não registrou tentativa.' } unless a

      { etapa: a.kinds, situacao: a.status, id_correios: a.order_correios_id, rastreio: a.tracking.presence,
        mensagem: (a.message.presence || a.error).to_s.truncate(300).presence }.compact
    end
  end
end
