module Ai
  # Preenche o NCM dos produtos que travam a NF-e ("Dados fiscais ausentes: NCM do SKU ...").
  #
  #   1. Outro tamanho do mesmo modelo já tem NCM (LEG-1791-P sem, LEG-1791-M com): copia. Sem IA.
  #   2. Senão a IA (OpenAI) escolhe, com as regras de docs/ia/regras_de_negocio.md e os produtos parecidos
  #      do catálogo (mesmo tipo de peça e mesma linha do SKU) como exemplos. Ela só pode escolher um NCM da
  #      lista das regras ou um que o catálogo já usa; qualquer outro é recusado.
  #
  # Grava direto no produto (decisão do dono: sem conferência humana) e registra tudo em AiFix.
  # Nunca levanta erro: devolve os SKUs que ficaram com NCM.
  #
  #   Ai::NcmFixer.call(%w[SOH-1780-P SOH-1780-M])  # => ["SOH-1780-P", "SOH-1780-M"]
  class NcmFixer
    # Um modelo que a IA não soube classificar só volta para ela depois disso (a rotina roda de hora em hora).
    RETRY_AFTER = 6.hours
    MAX_MODELS_PER_CALL = 25
    MIN_CATALOG_USES = 3
    EXAMPLES_PER_NCM = 4

    def self.enabled? = AiAgentSetting.on?(:ncm)
    def self.call(skus) = new(skus).call

    # NCMs que a IA pode gravar: os das regras e os que o catálogo já usa em pelo menos MIN_CATALOG_USES produtos.
    def self.allowed_ncms = new([]).send(:allowed_ncms)

    # LEG-1791-P → LEG-1791; SKU sem tamanho fica como está.
    def self.model_of(sku)
      parts = sku.to_s.split('-')
      parts.size >= 3 ? parts[0..-2].join('-') : sku.to_s
    end

    def initialize(skus)
      @skus = Array(skus).map(&:to_s).compact_blank.uniq
    end

    def call
      return [] unless self.class.enabled?

      products = Product.where(sku: @skus, ncm: [nil, '']).to_a
      return [] if products.empty?

      fixed = []
      for_ai = {}
      products.group_by { |p| self.class.model_of(p.sku) }.each do |model, items|
        if (ncm, origin = sibling_ncm(model))
          apply(model, items, ncm, origin, source: 'modelo_irmao', confidence: 1,
                reason: "Outros tamanhos do modelo #{model} já usam o NCM #{ncm}.")
          fixed.concat(items.map(&:sku))
        elsif recently_tried?(model)
          next
        else
          for_ai[model] = items
        end
      end
      fixed.concat(ask_ai(for_ai)) if for_ai.any?
      fixed
    rescue StandardError => e
      Rails.logger.error("[Ai::NcmFixer] #{e.class}: #{e.message}")
      fixed || []
    end

    private

    # NCM mais usado pelos outros SKUs do mesmo modelo (e a origem que vem junto).
    def sibling_ncm(model)
      rows = Product.where('sku LIKE ?', "#{Product.sanitize_sql_like(model)}-%").where.not(ncm: [nil, '']).pluck(:ncm, :origin)
      rows = rows.select { |ncm, _| ncm.to_s.match?(/\A\d{8}\z/) && ncm != '00000000' }
      return nil if rows.empty?

      rows.tally.max_by { |_, count| count }.first
    end

    def recently_tried?(model)
      AiFix.where(kind: 'ncm', subject: model, status: %w[sem_alteracao falhou]).where('created_at > ?', RETRY_AFTER.ago).exists?
    end

    def ask_ai(groups)
      return [] unless OpenAi.configured?

      groups.each_slice(MAX_MODELS_PER_CALL).flat_map { |slice| ask_ai_slice(slice.to_h) }
    end

    def ask_ai_slice(groups)
      allowed = allowed_ncms
      cases = groups.map { |model, items| case_for(model, items) }
      user = <<~TXT
        Classifique o NCM de cada modelo abaixo. Eles estão sem NCM e isso trava a nota fiscal.

        NCMs permitidos (só pode responder um destes; se nenhum servir, responda ncm vazio):
        #{allowed.map { |code| "- #{code}#{" (#{catalog_counts[code]} produtos no catálogo)" if catalog_counts[code]}" }.join("\n")}

        MODELOS:
        #{JSON.pretty_generate(cases)}
      TXT
      answer = OpenAi.json(system: system_prompt, user: user, schema: SCHEMA, name: 'ncm_decisions')

      decisions = Array(answer['decisions']).index_by { |d| d['model'].to_s }
      groups.flat_map do |model, items|
        decision = decisions[model]
        ncm = decision && decision['ncm'].to_s.gsub(/\D/, '')
        payload = { input: cases.find { |c| c[:modelo] == model }, output: decision }
        low = decision && AiAgentSetting.below_minimum?(decision['confidence'])
        if decision.nil? || !allowed.include?(ncm) || low
          AiFix.log!(kind: 'ncm', status: 'sem_alteracao', subject: model, source: 'ia', model: OpenAi.model,
                     summary: "A IA não definiu o NCM de #{model} (#{items.map(&:sku).join(', ')}).#{no_apply_reason(ncm, allowed, decision)}",
                     reasoning: decision&.dig('reason'), confidence: decision&.dig('confidence'), payload: payload)
          []
        else
          origin = decision['origin'].to_i.between?(0, 8) ? decision['origin'].to_i : 0
          apply(model, items, ncm, origin, source: 'ia', confidence: decision['confidence'], reason: decision['reason'], payload: payload)
          items.map(&:sku)
        end
      end
    rescue OpenAi::Failure => e
      groups.each_key do |model|
        AiFix.log!(kind: 'ncm', status: 'falhou', subject: model, source: 'ia', model: OpenAi.model, summary: e.message)
      end
      []
    end

    def apply(model, items, ncm, origin, source:, confidence:, reason:, payload: nil)
      now = Time.current
      changes = items.map { |p| { sku: p.sku, campo: 'ncm', antes: p.ncm.presence, depois: ncm } }
      # update_columns: dado direto, sem callbacks (como as correções manuais de produção).
      Product.where(id: items.map(&:id), ncm: [nil, '']).update_all(ncm: ncm, origin: origin, updated_at: now)
      AiFix.log!(kind: 'ncm', status: 'aplicada', subject: model, record: items.first, source: source,
                 model: (OpenAi.model if source == 'ia'), confidence: confidence, reasoning: reason, field_changes: changes, payload: payload,
                 summary: "NCM #{format_ncm(ncm)} gravado em #{items.size} SKU#{'s' if items.size > 1} do modelo #{model} " \
                          "(#{items.map(&:sku).join(', ')}).")
    end

    def case_for(model, items)
      product = items.first
      name = product.shopify_product_name.to_s
      type_word = name.split.first.to_s
      {
        modelo: model,
        skus: items.map(&:sku),
        nome: name.presence || '(sem nome)',
        tags: product.tags.to_s,
        fabricante: product.vendor.to_s,
        mesmo_tipo_de_peca: similar_by_name(type_word),
        mesma_linha_do_sku: similar_by_prefix(model.split('-').first)
      }
    end

    # Produtos com NCM cujo nome começa com a mesma palavra (ex.: "Legging", "Top", "Soho").
    def similar_by_name(word)
      return {} if word.size < 3

      summarize(Product.where('shopify_product_name LIKE ?', "#{Product.sanitize_sql_like(word)} %"))
    end

    def similar_by_prefix(prefix)
      return {} if prefix.blank?

      summarize(Product.where('sku LIKE ?', "#{Product.sanitize_sql_like(prefix)}-%"))
    end

    # { "61143000" => { produtos: 120, exemplos: ["Top Pure Seamless Preto", ...] } }
    def summarize(scope)
      rows = scope.where.not(ncm: [nil, '', '00000000']).limit(3_000).pluck(:ncm, :shopify_product_name)
      rows.group_by(&:first).sort_by { |_, list| -list.size }.first(5).to_h do |ncm, list|
        [ncm, { produtos: list.size, exemplos: list.map(&:last).compact.uniq.first(EXAMPLES_PER_NCM) }]
      end
    end

    def catalog_counts
      @catalog_counts ||= Product.where.not(ncm: [nil, '']).group(:ncm).count
    end

    def allowed_ncms
      used = catalog_counts.select { |ncm, count| count >= MIN_CATALOG_USES && ncm.match?(/\A\d{8}\z/) && ncm != '00000000' }.keys
      (Knowledge.reference_ncms + used).uniq
    end

    def no_apply_reason(ncm, allowed, decision)
      return '' if ncm.blank?
      return " Sugeriu #{ncm}, fora da lista permitida." unless allowed.include?(ncm)

      " Sugeriu #{ncm} com confiança de #{(decision['confidence'].to_f * 100).round}%, abaixo do mínimo configurado."
    end

    def format_ncm(code) = code.sub(/\A(\d{4})(\d{2})(\d{2})\z/, '\1.\2.\3')

    def system_prompt
      <<~PROMPT
        Você é o assistente fiscal do Honey, o sistema interno da Chase Brasil. Sua tarefa é classificar o NCM
        de produtos de vestuário para a NF-e. Siga as regras abaixo; elas valem mais do que seu conhecimento geral.

        #{Knowledge.for(:ncm)}

        Como decidir:
        - Leia o nome da peça (tipo de peça, tecido, linha "Seamless", "Cotton" etc.) e as tags.
        - Use os produtos parecidos do catálogo como evidência: o NCM que a Chase já usa no mesmo tipo de peça pesa mais.
        - Quando os exemplos estiverem divididos, aplique a regra de desempate das regras.
        - origin: 0 (nacional), a não ser que os exemplos mostrem outra origem.
        - confidence: de 0 a 1, o quanto você tem certeza.
        - reason: uma ou duas frases em português explicando a escolha (tipo de peça, tecido e quais exemplos pesaram).
        - Responda uma decisão para cada modelo, com o campo model igual ao "modelo" recebido.
      PROMPT
    end

    SCHEMA = {
      type: 'object', additionalProperties: false, required: ['decisions'],
      properties: {
        decisions: {
          type: 'array',
          items: {
            type: 'object', additionalProperties: false, required: %w[model ncm origin confidence reason],
            properties: {
              model: { type: 'string' }, ncm: { type: 'string' }, origin: { type: 'integer' },
              confidence: { type: 'number' }, reason: { type: 'string' }
            }
          }
        }
      }
    }.freeze
  end
end
