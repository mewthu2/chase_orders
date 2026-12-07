module Ai
  # NF-e de produção rejeitada pela SEFAZ: a IA lê a rejeição, o destinatário e os itens da nota com as regras
  # fiscais (docs/ia/regras_de_negocio.md) e escolhe ações de uma lista fechada. O Honey confere cada ação
  # antes de executar; a IA nunca escreve um valor livre no banco:
  #
  #   definir_ncm          NCM de um SKU da nota, só da lista permitida (Ai::NcmFixer.allowed_ncms)
  #   ibge_pelo_cep        código IBGE do destinatário recalculado pelo CEP dele (ViaCEP)
  #   limpar_ie            IE do destinatário só com números (tira pontos, traços e espaços)
  #   consultar_sefaz      consulta a nota pela chave (duplicidade 204, erro de comunicação)
  #   nova_nota            pedido de atacado do Honey: gera e transmite a nota de novo agora
  #
  # Depois de corrigir um dado de pedido de atacado do Honey, a nota nova sai na hora (sem esperar a rotina).
  # Mudança de imposto, CFOP, natureza ou IE inventada fica fora: só diagnóstico, para alguém resolver.
  class FiscalNoteDoctor
    ACTIONS = %w[definir_ncm ibge_pelo_cep limpar_ie consultar_sefaz nova_nota].freeze

    def self.call(note) = new(note).call

    def initialize(note)
      @note = note
      @order = note.b2b_order
    end

    def call
      return unless AiAgentSetting.on?(:nota_fiscal) && OpenAi.configured?
      return unless @note.rejeitada?

      context = note_context
      answer = OpenAi.json(system: system_prompt, user: "NOTA REJEITADA:\n#{JSON.pretty_generate(context)}", schema: SCHEMA, name: 'fiscal_note_fix')
      actions = AiAgentSetting.below_minimum?(answer['confidence']) ? [] : Array(answer['actions'])
      done = actions.filter_map { |action| run(action) }
      retried = retry_order if done.any? { |d| d[:retry] } || actions.any? { |a| a['type'] == 'nova_nota' }
      lines = done.map { |d| d[:text] }
      lines << retried if retried
      AiFix.log!(kind: 'nota_fiscal', status: done.any? || retried ? 'aplicada' : 'sem_alteracao', subject: subject, record: @note,
                 source: 'ia', model: OpenAi.model, confidence: answer['confidence'], reasoning: answer['diagnosis'],
                 field_changes: done.flat_map { |d| d[:changes] }.compact,
                 summary: lines.any? ? lines.join(' ') : "Não há correção automática segura: #{answer['diagnosis']}",
                 payload: { input: context, output: answer })
    rescue OpenAi::Failure => e
      AiFix.log!(kind: 'nota_fiscal', status: 'falhou', subject: subject, record: @note, source: 'ia', model: OpenAi.model, summary: e.message)
    end

    private

    def subject = "NF-e #{@note.number}/#{@note.series}#{" (pedido de atacado ##{@order.id})" if @order}"

    # Executa uma ação já conferida. Devolve { text:, changes:, retry: } ou nil quando recusada.
    def run(action)
      case action['type']
      when 'definir_ncm' then set_ncm(action['sku'].to_s, action['ncm'].to_s.gsub(/\D/, ''))
      when 'ibge_pelo_cep' then fix_ibge
      when 'limpar_ie' then clean_ie
      when 'consultar_sefaz' then consult
      end
    rescue StandardError => e
      { text: "A ação #{action['type']} falhou: #{e.message}." }
    end

    def set_ncm(sku, ncm)
      return nil unless items.any? { |i| i[:sku] == sku } && NcmFixer.allowed_ncms.include?(ncm)

      product = Product.find_by(sku: sku)
      return nil if product.nil? || product.ncm == ncm

      before = product.ncm
      product.update_columns(ncm: ncm, updated_at: Time.current)
      { text: "NCM do SKU #{sku}: #{before.presence || 'vazio'} → #{ncm}.", changes: [{ sku: sku, campo: 'ncm', antes: before, depois: ncm }], retry: true }
    end

    def fix_ibge
      source = recipient_source
      return nil unless source.respond_to?(:city_ibge_code) && source.respond_to?(:zip)

      ibge = Nfe::Ibge.lookup(source.zip).to_h[:ibge]
      return nil if ibge.blank? || ibge == source.city_ibge_code

      before = source.city_ibge_code
      source.update_columns(city_ibge_code: ibge, updated_at: Time.current)
      { text: "Código IBGE do destinatário: #{before.presence || 'vazio'} → #{ibge} (pelo CEP #{source.zip}).",
        changes: [{ campo: 'city_ibge_code', antes: before, depois: ibge }], retry: true }
    end

    def clean_ie
      source = recipient_source
      return nil unless source.respond_to?(:state_registration)

      before = source.state_registration.to_s
      digits = before.gsub(/\D/, '')
      return nil if digits.blank? || digits == before

      source.update_columns(state_registration: digits, updated_at: Time.current)
      { text: "IE do destinatário sem pontuação: #{before} → #{digits}.", changes: [{ campo: 'state_registration', antes: before, depois: digits }], retry: true }
    end

    def consult
      return nil unless @note.consultable?

      Nfe::Transmitter.call(@note, consult: true)
      @note.reload
      { text: "Consultei a nota na SEFAZ: #{FiscalNote::STATUS_LABELS[@note.status]} (#{@note.sefaz_status_code} #{@note.sefaz_message.to_s.truncate(120)})." }
    end

    # Pedido de atacado do Honey esperando o XML: gera e transmite a nota nova agora.
    def retry_order
      return nil unless @order && !@note.reload.autorizada? && B2bOrder.waiting_xml.exists?(id: @order.id)

      attempt = HoneyB2bLog.send_xml(@order)
      attempt&.success? ? 'Nota nova emitida e XML enviado ao Correios.' : "Tentei emitir a nota nova: #{HoneyB2bLog.problem_text(attempt).truncate(200)}"
    end

    def recipient_source
      return nil unless @order
      return @order.client if @order.sale?

      @order.transfer_location if @order.stock_transfer?
    end

    def items
      @items ||= begin
        doc = Nokogiri::XML(@note.xml.download)
        doc.remove_namespaces!
        doc.xpath('//det/prod').map do |prod|
          { sku: prod.at('cProd')&.text, descricao: prod.at('xProd')&.text, ncm: prod.at('NCM')&.text, cfop: prod.at('CFOP')&.text }
        end
      rescue StandardError
        []
      end
    end

    def recipient_xml
      doc = Nokogiri::XML(@note.xml.download)
      doc.remove_namespaces!
      dest = doc.at('//dest')
      return {} unless dest

      %w[CNPJ CPF xNome IE indIEDest].to_h { |tag| [tag, dest.at(tag)&.text] }
                                     .merge(%w[xLgr nro xBairro cMun xMun UF CEP].to_h { |tag| [tag, dest.at("enderDest/#{tag}")&.text] }).compact
    rescue StandardError
      {}
    end

    def note_context
      source = recipient_source
      {
        numero: @note.number, serie: @note.series, finalidade: @note.purpose, natureza: @note.nature&.description,
        emitente: { nome: @note.company&.selection_label, uf: @note.company&.state },
        rejeicao: { codigo: @note.sefaz_status_code, mensagem: @note.sefaz_message, erro: @note.error_message },
        pedido: @order && { id: @order.id, tipo: @order.kind, status: @order.status },
        destinatario_na_nota: recipient_xml,
        cadastro_do_destinatario: source && source.attributes.slice('registration', 'state_registration', 'ie_indicator', 'zip', 'city', 'state', 'city_ibge_code'),
        itens: items.first(60),
        ncms_permitidos: NcmFixer.allowed_ncms
      }
    end

    def system_prompt
      <<~PROMPT
        Você é o assistente fiscal do Honey (Chase Brasil). Uma NF-e de produção foi rejeitada pela SEFAZ.
        Diagnostique a causa e escolha as ações que resolvem. Siga as regras; elas valem mais do que seu conhecimento geral.

        #{Knowledge.for(:nota_fiscal, :ncm)}

        Ações possíveis (use só estas; o Honey confere cada uma antes de executar):
        - definir_ncm: troca o NCM de um SKU da nota (preencha sku e ncm; o ncm tem de estar em ncms_permitidos).
        - ibge_pelo_cep: recalcula o código IBGE do município do destinatário pelo CEP do cadastro.
        - limpar_ie: deixa a IE do destinatário só com números.
        - consultar_sefaz: consulta a nota pela chave (duplicidade 204 ou dúvida se foi autorizada).
        - nova_nota: gera uma nota nova (ex.: duplicidade 539, ou depois de corrigir um dado).
        Nas ações sem sku/ncm, mande esses campos vazios. Se nada for seguro, devolva actions vazio.
        diagnosis: em português simples, uma ou duas frases dizendo a causa e o que alguém precisa fazer se a IA não resolver.
        confidence: 0 a 1.
      PROMPT
    end

    SCHEMA = {
      type: 'object', additionalProperties: false, required: %w[diagnosis confidence actions],
      properties: {
        diagnosis: { type: 'string' }, confidence: { type: 'number' },
        actions: {
          type: 'array',
          items: {
            type: 'object', additionalProperties: false, required: %w[type sku ncm],
            properties: { type: { type: 'string', enum: ACTIONS }, sku: { type: 'string' }, ncm: { type: 'string' } }
          }
        }
      }
    }.freeze
  end
end
