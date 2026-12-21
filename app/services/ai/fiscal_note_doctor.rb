module Ai
  # NF-e de produção rejeitada pela SEFAZ: a IA lê a rejeição, o destinatário e os itens da nota com as regras
  # fiscais (docs/ia/regras_de_negocio.md) e escolhe ações de uma lista fechada. O Honey confere cada ação
  # antes de executar; a IA nunca escreve um valor livre no banco:
  #
  #   definir_ncm          NCM de um SKU da nota, só da lista permitida (Ai::NcmFixer.allowed_ncms)
  #   ibge_pelo_cep        código IBGE do destinatário recalculado pelo CEP dele (ViaCEP)
  #   limpar_ie            IE do destinatário só com números (tira pontos, traços e espaços)
  #   consultar_sefaz      consulta a nota pela chave (duplicidade 204, erro de comunicação)
  #   nova_nota            pedido de atacado do Honey ou remessa da Transferência Interna: gera e transmite
  #                        a nota de novo agora
  #
  # Depois de corrigir um dado, a nota nova sai na hora (sem esperar a rotina).
  # Mudança de imposto, CFOP, natureza ou IE inventada fica fora: só diagnóstico, para alguém resolver.
  #
  # Rejeição 539 (número já usado na SEFAZ por outro sistema que divide a série) não passa pela IA: a nota é
  # refeita com o próximo número da empresa e transmitida. Se esse número também estiver tomado, a rejeição
  # nova chama o agente de novo, uma nota por vez, até NUMBER_TAKEN_LIMIT seguidas.
  #
  # O agente lê cada rejeição uma vez. A mesma nota reenviada e recusada por outro motivo é lida de novo.
  class FiscalNoteDoctor
    ACTIONS = %w[definir_ncm ibge_pelo_cep limpar_ie consultar_sefaz nova_nota].freeze
    NUMBER_TAKEN_LIMIT = 15

    def self.call(note) = new(note).call

    # O agente já leu a rejeição atual desta nota (a última análise foi desta mesma rejeição).
    def self.analyzed?(note)
      last = AiFix.where(kind: 'nota_fiscal', record_type: 'FiscalNote', record_id: note.id).order(:id).last
      return false unless last

      seen = last.payload.to_h.deep_stringify_keys.dig('input', 'rejeicao')
      seen.nil? || (seen['codigo'].to_s == note.sefaz_status_code.to_s && seen['mensagem'].to_s == note.sefaz_message.to_s)
    end

    def initialize(note)
      @note = note
      @order = note.b2b_order
    end

    def call
      return unless AiAgentSetting.on?(:nota_fiscal)
      return unless @note.rejeitada?
      return if @note.supplier_return
      return take_next_number if number_taken?
      return unless OpenAi.configured?

      context = note_context
      answer = OpenAi.json(system: system_prompt, user: "NOTA REJEITADA:\n#{JSON.pretty_generate(context)}", schema: SCHEMA, name: 'fiscal_note_fix')
      actions = AiAgentSetting.below_minimum?(answer['confidence']) ? [] : Array(answer['actions'])
      done = actions.filter_map { |action| run(action) }
      retried = remake_text if done.any? { |d| d[:retry] } || actions.any? { |a| a['type'] == 'nova_nota' }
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

    # Com a empresa: a numeração é por empresa, e "NF-e 2/3" de duas filiais são casos diferentes.
    def subject
      origin = if @order then " (pedido de atacado ##{@order.id})"
               elsif shipment then " (transferência ##{shipment.internal_transfer_id})"
               end
      "NF-e #{@note.number}/#{@note.series}#{origin} · #{@note.company&.trade_name.presence || @note.company&.legal_name}"
    end

    def shipment = @note.internal_transfer_shipment

    def number_taken? = Nfe::Transmitter::NUMBER_TAKEN_CODES.include?(@note.sefaz_status_code.to_s)

    def rejection_context
      { numero: @note.number, serie: @note.series, rejeicao: { codigo: @note.sefaz_status_code, mensagem: @note.sefaz_message, erro: @note.error_message } }
    end

    # 539: o número foi usado por outro sistema. Refaz a nota com o próximo número da empresa e transmite.
    def take_next_number
      return if superseded?

      taken = taken_in_a_row
      lines = ["O número #{@note.number} da série #{@note.series} já foi usado na SEFAZ por outro sistema."]
      fresh = taken.size < NUMBER_TAKEN_LIMIT ? remake : nil
      status = 'sem_alteracao'
      if taken.size >= NUMBER_TAKEN_LIMIT
        lines << "Os números #{taken.min} a #{taken.max} estavam todos tomados. Confira o último número que o outro sistema emitiu nesta série, " \
                 "acerte o Próximo número da empresa em Empresas e emita de novo."
      elsif fresh.is_a?(FiscalNote)
        status = 'aplicada'
        lines << "Refiz a nota com o nº #{fresh.number}: #{remade_result(fresh)}"
      else
        lines << (fresh || "Refaça a nota pela tela de emissão: o Honey já usa o próximo número (#{@note.company&.current_nfe_number(@note.environment)}).")
      end
      AiFix.log!(kind: 'nota_fiscal', status: status, subject: subject, record: @note, source: 'sefaz', confidence: 1,
                 reasoning: 'Rejeição 539: duplicidade com chave diferente. O número está tomado; a nota é refeita com o próximo.',
                 summary: lines.join(' '), payload: { input: rejection_context, output: { numero_novo: fresh.try(:number) } })
    rescue StandardError => e
      AiFix.log!(kind: 'nota_fiscal', status: 'falhou', subject: subject, record: @note, source: 'sefaz',
                 summary: "Não consegui refazer a nota com o próximo número: #{e.message}", payload: { input: rejection_context })
    end

    def remade_result(note)
      return "#{FiscalNote::STATUS_LABELS[note.status]} (#{note.sefaz_status_code} #{note.sefaz_message.to_s.truncate(120)})." unless note.autorizada?
      return 'autorizada. A remessa continua reservada: falta clicar em Enviar na transferência.' if shipment&.reload&.reservado?

      'autorizada.'
    end

    # Notas da mesma origem, da mais nova para trás, recusadas seguidas por número tomado.
    def taken_in_a_row
      same_origin.order(id: :desc).to_a.take_while { |n| n.rejeitada? && Nfe::Transmitter::NUMBER_TAKEN_CODES.include?(n.sefaz_status_code.to_s) }.map(&:number)
    end

    def same_origin
      scope = FiscalNote.where(environment: @note.environment)
      if @note.internal_transfer_shipment_id then scope.where(internal_transfer_shipment_id: @note.internal_transfer_shipment_id)
      elsif @note.b2b_order_id then scope.where(b2b_order_id: @note.b2b_order_id, role: @note.role)
      else scope.where(id: @note.id)
      end
    end

    # Já há nota mais nova para a mesma origem: esta ficou para trás e não se refaz.
    def superseded? = same_origin.where('id > ?', @note.id).exists?

    # Gera e transmite a nota nova da origem. Devolve a nota nova, um texto (quando não dá) ou nil.
    def remake
      if @order
        return 'O pedido de atacado não está mais esperando a nota.' unless B2bOrder.waiting_xml.exists?(id: @order.id)

        HoneyB2bLog.send_xml(@order)
        same_origin.where('id > ?', @note.id).order(:id).last || 'Tentei emitir a nota nova, mas ela não foi gerada.'
      elsif shipment
        shipment.with_lock do
          next 'A remessa não está mais reservada (já foi enviada ou cancelada).' unless shipment.sendable?

          InternalTransferInvoicer.call(shipment)
        end
      end
    end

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

    # Depois de corrigir um dado: gera e transmite a nota nova agora (pedido de atacado esperando o XML ou
    # remessa da Transferência Interna ainda reservada).
    def remake_text
      return nil if @note.reload.autorizada?

      if @order
        return nil unless B2bOrder.waiting_xml.exists?(id: @order.id)

        attempt = HoneyB2bLog.send_xml(@order)
        attempt&.success? ? 'Nota nova emitida e XML enviado ao Correios.' : "Tentei emitir a nota nova: #{HoneyB2bLog.problem_text(attempt).truncate(200)}"
      elsif shipment&.sendable?
        fresh = remake
        fresh.is_a?(FiscalNote) ? "Nota nova nº #{fresh.number}: #{remade_result(fresh)}" : fresh
      end
    rescue InternalTransferInvoicer::Error => e
      "Tentei emitir a nota nova: #{e.message.truncate(200)}"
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
        - nova_nota: gera uma nota nova (ex.: depois de corrigir um dado no cadastro).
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
