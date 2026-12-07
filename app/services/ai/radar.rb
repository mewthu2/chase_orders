module Ai
  # Onde o agente está atuando agora: os pedidos e notas parados que ele vigia, em cada área, com o que ele já
  # fez em cada um (a última AiFix). Só leitura, para o painel "Agente em ação".
  #
  # state: aguardando (ele age na próxima rodada), corrigido (gravou; falta a rotina seguir),
  #        precisa (não achou correção segura), falhou (OpenAI fora do ar etc.)
  class Radar
    LOOKBACK = 3.days
    Case = Struct.new(:area, :ref, :title, :detail, :state, :fix, :since, :link, :contact, keyword_init: true)

    STATES = {
      'aguardando' => ['Na fila do agente', 'blue', 'fa-hourglass-half'],
      'corrigido' => ['Corrigido, seguindo', 'green', 'fa-circle-check'],
      'cliente' => ['Esperando o cliente', 'purple', 'fa-comments'],
      'precisa' => ['Precisa de alguém', 'yellow', 'fa-user-gear'],
      'falhou' => ['Falhou', 'red', 'fa-plug-circle-xmark']
    }.freeze
    FIX_STATE = { 'aplicada' => 'corrigido', 'sem_alteracao' => 'precisa', 'falhou' => 'falhou' }.freeze

    def cases
      @cases ||= ncm_cases + address_cases + note_cases
    end

    def by_area = cases.group_by(&:area)

    # Pedidos de atacado do Honey parados na nota por NCM: um caso por pedido, com os modelos sem NCM.
    def ncm_cases
      B2bOrder.waiting_xml.includes(:client, :transfer_location).filter_map do |order|
        last = Attempt.where(b2b_order_id: order.id, kinds: :send_xml_honey).order(:id).last
        next unless last && last.status == 'error' && last.error.to_s.include?('NCM do SKU')

        skus = last.error.to_s.scan(Doctor::MISSING_NCM).flatten.uniq
        still_missing = Product.where(sku: skus, ncm: [nil, '']).pluck(:sku)
        models = skus.map { |sku| NcmFixer.model_of(sku) }.uniq
        fixes = AiFix.where(kind: 'ncm', subject: models).order(:id).group_by(&:subject).transform_values(&:last)
        state = if still_missing.empty? then 'corrigido'
                elsif still_missing.any? { |sku| fixes[NcmFixer.model_of(sku)]&.status == 'sem_alteracao' } then 'precisa'
                elsif still_missing.any? { |sku| fixes[NcmFixer.model_of(sku)]&.status == 'falhou' } then 'falhou'
                else 'aguardando'
                end
        Case.new(area: 'ncm', ref: order, title: "#{kind_label(order)} ##{order.id} · #{destination(order)}",
                 detail: still_missing.empty? ? "#{models.size} modelo(s) com NCM preenchido. A nota sai na próxima rodada do Log02." :
                                                "#{still_missing.size} SKU(s) sem NCM em #{models.size} modelo(s): #{models.first(6).join(', ')}#{'…' if models.size > 6}",
                 state: state, fix: fixes.values.max_by(&:id), since: last.created_at, link: [:order, order])
      end
    end

    # Pedidos do site recusados pelo Correios por CEP inexistente e ainda não criados.
    def address_cases
      latest = Attempt.where(kinds: AddressFixer::KIND).where('created_at >= ?', LOOKBACK.ago).where.not(tiny_order_id: nil)
                      .order(:id).group_by(&:tiny_order_id).values.map(&:last)
                      .select { |a| a.status == 'error' && a.message.to_s.match?(AddressFixer::CEP_ERROR) }
      return [] if latest.empty?

      ids = latest.map(&:tiny_order_id)
      created = Attempt.where(kinds: AddressFixer::KIND, status: :success, tiny_order_id: ids).pluck(:tiny_order_id).to_set
      fixes = AiFix.where(kind: 'endereco', subject: ids.map { |id| AddressFixer.subject_for(id) }).order(:id).index_by(&:subject)
      corrections = AddressCorrection.where(tiny_order_id: ids.map(&:to_s)).where.not(cep: [nil, '']).index_by(&:tiny_order_id)
      contacts = AiCustomerContact.where(tiny_order_id: ids.map(&:to_s)).includes(conversation: :contact).index_by(&:tiny_order_id)
      latest.reject { |a| created.include?(a.tiny_order_id) }.map do |attempt|
        fix = fixes[AddressFixer.subject_for(attempt.tiny_order_id)]
        correction = corrections[attempt.tiny_order_id.to_s]
        contact = contacts[attempt.tiny_order_id.to_s]
        state = if correction then 'corrigido'
                elsif %w[enviado aguardando_numero].include?(contact&.status) then 'cliente'
                else FIX_STATE[fix&.status] || 'aguardando'
                end
        Case.new(area: 'endereco', ref: attempt, title: "Pedido do site #{attempt.tiny_order_id}",
                 detail: correction ? "CEP corrigido para #{correction.cep}. O Correios cria o pedido na próxima rodada." : attempt.message.to_s.split(' Corrija').first,
                 state: state, fix: fix, since: attempt.created_at, link: [:attempts, attempt.tiny_order_id], contact: contact)
      end
    end

    # NF-e de produção rejeitadas nos últimos dias.
    def note_cases
      notes = FiscalNote.rejeitada.producao.where('updated_at > ?', LOOKBACK.ago).includes(:b2b_order).to_a
      fixes = AiFix.where(kind: 'nota_fiscal', record_type: 'FiscalNote', record_id: notes.map(&:id)).order(:id).index_by(&:record_id)
      notes.map do |note|
        fix = fixes[note.id]
        Case.new(area: 'nota_fiscal', ref: note, title: "NF-e #{note.number}/#{note.series}#{" · pedido ##{note.b2b_order_id}" if note.b2b_order_id}",
                 detail: "Rejeição #{note.sefaz_status_code}: #{note.sefaz_message.to_s.sub(/\ARejei[çc][ãa]o:\s*/i, '').truncate(140)}",
                 state: FIX_STATE[fix&.status] || 'aguardando', fix: fix, since: note.updated_at, link: [:note, note])
      end
    end

    private

    def kind_label(order)
      { 'sale' => 'Atacado', 'stock_transfer' => 'Abastecimento', 'b2c_transfer' => 'Transferência B2C' }[order.kind] || 'Pedido'
    end

    def destination(order)
      order.sale? ? (order.client&.business_name.presence || order.client&.responsible_name) : (order.transfer_location&.name || 'Filial B2C')
    end
  end
end
