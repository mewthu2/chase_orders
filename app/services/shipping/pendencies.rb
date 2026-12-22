module Shipping
  # Pendências dos envios (Log03 = site, Log02 = atacado): só os pedidos travados em alguma etapa (criação no
  # Correios, nota, XML, rastreio), com o erro, o tipo do problema e o que o Agente de Completude já fez em cada
  # um. É a tela que substitui o Acompanhamento: a equipe olha só o que precisa dela.
  #
  # Não conta como pendência a espera normal do Correios ("indisponível para faturamento ou já faturado") nem o
  # rastreio que ainda não saiu nos primeiros 2 dias (o objeto pode não ter sido postado).
  class Pendencies
    LOOKBACK = 7.days
    TRACKING_GRACE = 2.days

    Row = Struct.new(:key, :channel, :order_ref, :order, :customer, :step, :step_label, :problem, :error, :tries, :since,
                     :agent_state, :fix, :attempt, :note, :missing, keyword_init: true)
    # Produto que falta no armazém para um pedido (row.missing) ou somado em vários (missing_summary).
    Missing = Struct.new(:sku, :name, :image, :quantity, :orders, keyword_init: true)

    B2C_STEPS = {
      'create_correios_order' => [1, 'Criação no Correios'],
      'emission_invoice' => [2, 'Emissão da nota'],
      'send_xml' => [3, 'Envio do XML'],
      'get_tracking' => [4, 'Rastreio']
    }.freeze
    B2B_STEPS = {
      'creation' => [2, 'Criação no Correios', 'create_correios_order_honey'],
      'invoice' => [3, 'NF-e e XML', 'send_xml_honey'],
      'tracking' => [4, 'Rastreio', 'get_tracking_honey']
    }.freeze

    PROBLEMS = {
      'estoque' => ['Sem estoque', 'orange', 'O armazém do Correios não tem o produto: precisa repor ou tirar do pedido.'],
      'endereco' => ['Endereço / CEP', 'purple', 'O Correios recusou o endereço ou o CEP do cliente.'],
      'ncm' => ['NCM', 'yellow', 'Produto sem NCM: a nota não sai.'],
      'nota' => ['Nota fiscal', 'red', 'A nota foi rejeitada ou não saiu.'],
      'sem_rastreio' => ['Sem rastreio há dias', '#39c5cf', 'O Correios ainda não gerou o código de rastreio: confira se o pedido foi postado.'],
      'nao_achado' => ['Pedido não achado no Correios', 'red', 'O Correios não encontra o número do pedido: confira no Correios se ele existe.'],
      'conexao' => ['Sistema fora do ar', 'gray', 'Tiny, Correios ou SEFAZ não responderam. Costuma passar sozinho.'],
      'outro' => ['Outro', 'blue', 'Veja o erro na linha.']
    }.freeze

    PROBLEM_ICONS = {
      'estoque' => 'fas fa-box-open', 'endereco' => 'fas fa-map-location-dot', 'ncm' => 'fas fa-barcode', 'nota' => 'fas fa-file-invoice',
      'sem_rastreio' => 'fas fa-truck-fast', 'nao_achado' => 'fas fa-magnifying-glass', 'conexao' => 'fas fa-plug-circle-xmark', 'outro' => 'fas fa-circle-question'
    }.freeze

    # Problemas que o agente não resolve (falta produto, postagem, pedido sumido no Correios): vão direto para a equipe.
    HUMAN = %w[estoque sem_rastreio nao_achado].freeze

    # O que a pessoa faz em cada tipo de problema (b2c = site/Log03, b2b = atacado/Log02).
    GUIDANCE = {
      'estoque' => { 'b2c' => 'Reponha o produto no armazém do Log03 (se o Log02 tiver, gere a transferência aqui embaixo) ou tire o item do pedido no Tiny. Depois o sistema tenta sozinho.',
                     'b2b' => 'Transfira o produto para o Log02 (se o Log03 tiver, gere a transferência aqui embaixo) ou tire o item do pedido. Depois clique em Rodar a etapa agora.' },
      'endereco' => { 'b2c' => 'O agente tenta corrigir o CEP sozinho e, se precisar, fala com a cliente no WhatsApp. Se não der, corrija o endereço no Tiny ou ensine o agente.',
                      'b2b' => 'Corrija o endereço do cliente ou da loja no cadastro e rode a etapa de novo.' },
      'ncm' => { 'b2c' => 'O agente preenche o NCM sozinho na maioria das vezes. Se ele não achar, ensine o NCM certo.',
                 'b2b' => 'O agente preenche o NCM sozinho na maioria das vezes. Se ele não achar, ensine o NCM certo e rode a etapa.' },
      'nota' => { 'b2c' => 'Veja o motivo da rejeição nas tentativas. O agente corrige o que for seguro; o resto, ensine a ele.',
                  'b2b' => 'Abra a aba Nota fiscal do pedido (o N) e veja o motivo. O agente corrige o que for seguro.' },
      'sem_rastreio' => { 'b2c' => 'O Correios ainda não gerou o rastreio: confira com o Correios se o pedido foi separado e postado.',
                          'b2b' => 'O Correios ainda não gerou o rastreio: confira com o Correios se o pedido foi separado e postado.' },
      'nao_achado' => { 'b2c' => 'O Correios não acha o pedido: confira se ele foi cancelado lá. Se não existir, crie de novo pela etapa.',
                        'b2b' => 'O Correios não acha o pedido: confira se ele foi cancelado lá. Se não existir, fale com o suporte para recriar.' },
      'conexao' => { 'b2c' => 'Tiny, Correios ou SEFAZ fora do ar. Costuma passar sozinho; se passar de 1 hora, avise o suporte.',
                     'b2b' => 'Correios ou SEFAZ fora do ar. Costuma passar sozinho; se passar de 1 hora, avise o suporte.' },
      'outro' => { 'b2c' => 'Veja o erro completo e as tentativas. Se o agente não resolver, ensine a ele como resolver.',
                   'b2b' => 'Veja o erro completo e as tentativas. Se o agente não resolver, ensine a ele como resolver.' }
    }.freeze

    # Estado do agente na pendência (mesmas cores do Radar).
    AGENT = {
      'humano' => ['Só uma pessoa resolve', 'orange', 'Este tipo de problema (estoque, postagem, pedido sumido no Correios) está fora do alcance do agente.'],
      'corrigido' => ['Agente corrigiu', 'green', 'O agente gravou a correção. A rotina segue na próxima rodada.'],
      'precisa' => ['Precisa de alguém', 'yellow', 'O agente olhou e não achou correção segura: precisa de uma pessoa.'],
      'falhou' => ['Agente falhou', 'red', 'O agente tentou e deu erro (ex.: IA fora do ar).'],
      'aguardando' => ['Agente ainda não atuou', 'blue', 'O agente age depois de 3 tentativas seguidas com erro e 30 minutos parado.']
    }.freeze
    FIX_STATE = { 'aplicada' => 'corrigido', 'sem_alteracao' => 'precisa', 'falhou' => 'falhou' }.freeze

    def self.problem_for(text)
      t = text.to_s
      if t.match?(/n[ãa]o disponibilizou o c[óo]digo de rastreio|rastreio n[ãa]o dispon[íi]vel/i) then 'sem_rastreio'
      elsif t.match?(/pedido n[ãa]o localizado/i) then 'nao_achado'
      elsif t.include?(Correios::StuckOrders::STOCK_ERROR_MESSAGE) || t.match?(/estoque/i) then 'estoque'
      elsif t.match?(Ai::AddressFixer::CEP_ERROR) || t.match?(/\bCEP\b|endere[çc]o|bairro|logradouro/i) then 'endereco'
      elsif t.match?(/NCM/) then 'ncm'
      elsif t.match?(/rejei[çc][ãa]o|sefaz|nota fiscal|NF-?e/i) then 'nota'
      elsif t.match?(/timeout|timed out|connection|conex[ãa]o|reset|indispon[íi]vel|\b50[0234]\b|token/i) then 'conexao'
      else 'outro'
      end
    end

    # ---- Log03 (site) ----
    def b2c
      rows = B2C_STEPS.flat_map { |kind, (step, label)| b2c_step(kind, step, label) }
      # Um pedido aparece uma vez só, na etapa mais adiantada em que travou.
      rows = rows.group_by(&:key).map { |_, list| list.max_by(&:step) }
      attach_b2c_customers(rows)
      attach_products(rows)
      attach_b2c_fixes(rows)
      rows.sort_by(&:since)
    end

    # ---- Log02 (atacado do Honey) ----
    def b2b
      base = B2bOrder.honey_flow.includes(:client, :transfer_location)
      orders = (base.aprovado.where(correios_order_id: nil, log_ignored: false).to_a + base.waiting_xml.to_a + base.waiting_tracking.to_a).uniq(&:id)
      return [] if orders.empty?

      ids = orders.map(&:id)
      last_ids = Attempt.where(b2b_order_id: ids, kinds: Attempt::HONEY_KINDS).group(:b2b_order_id).maximum(:id).values
      last = Attempt.where(id: last_ids).select(:id, :kinds, :status, :error, :message, :b2b_order_id, :created_at).index_by(&:b2b_order_id)
      notes = FiscalNote.latest_by_order(ids)
      streaks = b2b_streaks(ids)
      rows = orders.filter_map do |order|
        stage = order.log_stage
        step, label, kind = B2B_STEPS[stage]
        next unless step

        attempt = last[order.id]
        failed = attempt && !attempt.success? && attempt.kinds == kind
        note = notes[order.id]
        rejected = stage == 'invoice' && note && %w[rejeitada erro].include?(note[:status])
        next unless failed || rejected

        text = failed ? HoneyB2bLog.problem_text(attempt) : "NF-e nº #{note[:number]} #{note[:status]}"
        since = failed ? (streaks.dig([order.id, kind], :since) || attempt.created_at) : (attempt&.created_at || order.updated_at)
        next if stage == 'tracking' && since > TRACKING_GRACE.ago

        Row.new(key: "b2b-#{order.id}", channel: 'b2b', order_ref: "##{order.id}", order: order, customer: order_destination(order),
                step: step, step_label: label, problem: self.class.problem_for(text), error: text,
                tries: failed ? streaks.dig([order.id, kind], :tries) || 1 : 1,
                since: since, attempt: attempt)
      end
      ActiveRecord::Associations::Preloader.new(records: rows.select { |r| r.problem == 'estoque' }.map(&:order), associations: :b2b_order_items).call
      rows.each { |r| r.missing = missing_items(r) { |sku| r.order.b2b_order_items.select { |i| i.sku.to_s.casecmp?(sku) }.sum { |i| i.quantity.to_i } } }
      attach_products(rows)
      attach_b2b_fixes(rows)
      rows.sort_by(&:since)
    end

    # Quantos pedidos esperam a decisão de alguém na etapa 1 do Log02 (não é erro).
    def b2b_awaiting_approval
      B2bOrder.honey_flow.where(correios_order_id: nil, xml_sent_at: nil, log_ignored: false).where.not(status: %i[aprovado cancelado])
              .where('created_at > ?', 6.months.ago).to_a.count { |o| o.log_stage == 'review' }
    end

    private

    def b2c_step(kind, step, label)
      key_sql = 'COALESCE(tiny_order_id, order_correios_id)'
      failed_sql = "status IN (#{Attempt.statuses.values_at('error', 'fail').join(', ')})"
      # Todos os status listados de propósito: assim o MySQL usa o índice (kinds, status, created_at) e lê só os 7
      # dias. Sem eles, lia todas as tentativas do tipo (o XML tem quase 2 milhões).
      stats = Attempt.where(kinds: kind, status: Attempt.statuses.values + [nil]).where('created_at >= ?', LOOKBACK.ago)
                     .group(Arel.sql(key_sql))
                     .pluck(Arel.sql(key_sql), Arel.sql('MAX(id)'), Arel.sql("SUM(#{failed_sql})"), Arel.sql("MIN(CASE WHEN #{failed_sql} THEN created_at END)"))
                     .reject { |key, *| key.nil? } # rastreio antigo, gravado sem o número do pedido
                     .to_h { |key, last_id, tries, first_at| [key, { last_id: last_id, tries: tries.to_i, since: first_at }] }
      latest = Attempt.where(id: stats.values.pluck(:last_id), status: %i[error fail])
                      .select(:id, :kinds, :status, :error, :message, :tiny_order_id, :order_correios_id, :created_at).to_a
      latest.reject! { |a| (a.message.presence || a.error).blank? || Ai::QueueDoctor.waiting?(a.message.presence || a.error) }
      return [] if latest.empty?

      # Duas consultas, cada uma no seu índice: com OR o MySQL lia todas as tentativas do tipo.
      done = Attempt.where(kinds: kind, status: :success)
      done_tiny = done.where(tiny_order_id: latest.filter_map(&:tiny_order_id)).distinct.pluck(:tiny_order_id).to_set
      done_correios = done.where(order_correios_id: latest.filter_map(&:order_correios_id)).distinct.pluck(:order_correios_id).to_set

      sent_at = kind == 'get_tracking' ? xml_sent_at(latest.filter_map(&:order_correios_id)) : {}

      latest.filter_map do |a|
        next if (a.tiny_order_id && done_tiny.include?(a.tiny_order_id)) || (a.order_correios_id && done_correios.include?(a.order_correios_id))

        key = a.tiny_order_id || a.order_correios_id
        since = sent_at[a.order_correios_id] || stats.dig(key, :since) || a.created_at
        text = a.message.presence || a.error
        problem = self.class.problem_for(text)
        # O código que ainda não saiu nos primeiros dias é normal, tanto na etapa do rastreio quanto na resposta do XML.
        next if (kind == 'get_tracking' || problem == 'sem_rastreio') && since > TRACKING_GRACE.ago

        Row.new(key: "b2c-#{key}", channel: 'b2c', order_ref: a.tiny_order_id.to_s.presence || "Correios #{a.order_correios_id}",
                step: step, step_label: label, problem: problem, error: text.to_s.squish,
                tries: stats.dig(key, :tries) || 1, since: since, attempt: a)
      end
    end

    # Sem rastreio conta desde o envio do XML: a primeira tentativa de rastreio só existe há até 7 dias.
    def xml_sent_at(correios_ids)
      Attempt.where(kinds: :send_xml, status: :success, order_correios_id: correios_ids).group(:order_correios_id).minimum(:created_at)
    end

    # Produtos que o Correios disse que faltam, com a quantidade do pedido (o bloco acha a quantidade do SKU).
    def missing_items(row)
      return [] unless row.problem == 'estoque' && row.error.to_s.include?(Correios::StuckOrders::STOCK_ERROR_MESSAGE)

      Correios::StuckOrders.extract_missing_stock_product_codes(row.error).map { |sku| Missing.new(sku: sku, quantity: [yield(sku).to_i, 1].max, orders: 1) }
    end

    def attach_products(rows)
      items = rows.flat_map { |r| r.missing || [] }
      return if items.empty?

      products = Product.where(sku: items.map(&:sku).uniq).pluck(:sku, :shopify_product_name, :image_url).index_by { |sku, *| sku.to_s.upcase }
      items.each { |i| _, i.name, i.image = products[i.sku.upcase] }
    end

    # Tentativas desde o último sucesso de cada pedido em cada etapa: quantas e desde quando (uma consulta para todos).
    def b2b_streaks(ids)
      scope = Attempt.where(b2b_order_id: ids, kinds: Attempt::HONEY_KINDS)
      last_ok = scope.where(status: :success).group(:b2b_order_id, :kinds).select('b2b_order_id, kinds, MAX(id) AS last_id')
      scope.joins("LEFT JOIN (#{last_ok.to_sql}) ok ON ok.b2b_order_id = attempts.b2b_order_id AND ok.kinds = attempts.kinds")
           .where('attempts.id > COALESCE(ok.last_id, 0)').group('attempts.b2b_order_id', 'attempts.kinds')
           .pluck('attempts.b2b_order_id', 'attempts.kinds', Arel.sql('COUNT(*)'), Arel.sql('MIN(attempts.created_at)'))
           .to_h { |order_id, kind, tries, since| [[order_id, Attempt.kinds.key(kind) || kind], { tries: tries, since: since }] }
    end

    # Nome do cliente: vem dos params da criação no Correios (as outras etapas não guardam o cliente).
    def attach_b2c_customers(rows)
      ids = rows.filter_map { |r| r.attempt.tiny_order_id }
      return if ids.empty?

      creates = Attempt.where(kinds: :create_correios_order, tiny_order_id: ids).where.not(params: [nil, ''])
                       .select(:id, :tiny_order_id, :params).order(:id).index_by(&:tiny_order_id)
      rows.each { |r| r.customer = creates[r.attempt.tiny_order_id]&.customer_info&.dig(:nome) }
      rows.each do |r|
        r.missing = missing_items(r) { |sku| AttemptParamsText.item_quantity(creates[r.attempt.tiny_order_id]&.params, sku).tr(',', '.').to_f.ceil }
      end
    end

    def attach_b2c_fixes(rows)
      fixes = recent_fixes(%w[fila endereco nota_fiscal ncm])
      by_order = Hash.new { |h, k| h[k] = [] }
      fixes.each { |f| f.subject.to_s.scan(/\d{6,}/).each { |id| by_order[id] << f } }
      rows.each { |r| apply_fix(r, by_order[r.attempt.tiny_order_id.to_s].max_by(&:id)) }
    end

    def attach_b2b_fixes(rows)
      fixes = recent_fixes(%w[fila nota_fiscal ncm])
      notes = FiscalNote.where(id: fixes.select { |f| f.record_type == 'FiscalNote' }.map(&:record_id)).pluck(:id, :b2b_order_id).to_h
      by_order = Hash.new { |h, k| h[k] = [] }
      fixes.each do |f|
        id = f.subject.to_s[/pedido de atacado #(\d+)/, 1] || notes[f.record_id]&.to_s
        by_order[id.to_s] << f if id
      end
      rows.each { |r| apply_fix(r, by_order[r.order.id.to_s].max_by(&:id)) }
    end

    def recent_fixes(kinds)
      AiFix.where(kind: kinds).where('created_at > ?', (LOOKBACK + 1.day).ago).where.not(status: 'superado')
           .select(:id, :kind, :status, :subject, :summary, :record_type, :record_id, :created_at).to_a
    end

    # Correção do agente só conta se for depois do erro começar (uma correção antiga não explica o erro de agora).
    def apply_fix(row, fix)
      fix = nil if fix && fix.created_at < row.since - 1.hour
      row.fix = fix
      row.agent_state = FIX_STATE[fix&.status] || (HUMAN.include?(row.problem) ? 'humano' : 'aguardando')
    end

    public

    # Precisa de alguém: o agente não achou correção, falhou, ou o problema está fora do alcance dele.
    def self.needs_person?(row) = %w[precisa falhou humano].include?(row.agent_state)

    # O que repor: os produtos em falta somados, do que trava mais pedidos para o que trava menos.
    def self.missing_summary(rows)
      rows.flat_map { |r| r.missing || [] }.group_by { |i| i.sku.upcase }.map do |_, list|
        Missing.new(sku: list.first.sku, name: list.first.name, image: list.first.image, quantity: list.sum(&:quantity), orders: list.size)
      end.sort_by { |i| [-i.orders, -i.quantity, i.sku] }
    end

    # O texto do agente sem a etapa e o número do pedido na frente (a linha já mostra os dois).
    def self.fix_text(fix) = fix&.summary.to_s.sub(/\A[^:]*\(pedido [^)]*\):\s*/, '')

    # O que o agente fez hoje neste canal (site = pedidos do Tiny; atacado = pedidos do Honey e as notas deles).
    def self.agent_today(channel)
      fixes = AiFix.where('created_at >= ?', Time.current.beginning_of_day).where.not(status: 'superado').order(:id).to_a
      mine = fixes.select { |f| [channel, 'ambos'].include?(channel_of(f)) }
      { fixed: mine.count { |f| f.status == 'aplicada' }, open: mine.count { |f| %w[sem_alteracao falhou].include?(f.status) }, last: mine.last }
    end

    def self.channel_of(fix)
      subject = fix.subject.to_s
      return 'b2b' if subject.include?('atacado') || (fix.record_type == 'FiscalNote' && FiscalNote.where(id: fix.record_id).where.not(b2b_order_id: nil).exists?)
      return 'b2c' if subject.match?(/\d{6,}/) || fix.kind == 'endereco'

      'ambos' # NCM do produto vale para os dois
    end

    def order_destination(order)
      order.client&.business_name.presence || order.client&.responsible_name.presence || order.transfer_location&.name.presence ||
        order.receiver_name.presence || '—'
    end
  end
end
