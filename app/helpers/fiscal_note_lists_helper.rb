# Tabelas de Todas as Notas Fiscais (Financeiro) e das Notas da Logística (FiscalNoteListsController). A mesma
# montagem serve à tela, à planilha e ao ZIP dos XML, que baixa exatamente o que os filtros mostram.
module FiscalNoteListsHelper
  FISCAL_LIST_STATUSES = {
    'rascunho' => ['Gerada, falta emitir', 'yellow', 'Gerada e assinada para conferir. Só vai à SEFAZ quando alguém clicar em Emitir na SEFAZ.'],
    'assinada' => ['Assinada', 'blue', 'Arquivo pronto e assinado. Falta enviar à SEFAZ.'],
    'autorizada' => ['Autorizada', 'green', 'A SEFAZ aceitou a nota e ela vale.'],
    'rejeitada' => ['Rejeitada', 'red', 'A SEFAZ recusou a nota. O motivo aparece nos detalhes.'],
    'cancelada' => ['Cancelada', 'purple', 'Era uma nota autorizada e foi cancelada.'],
    'erro' => ['Erro', 'orange', 'Não deu para assinar ou enviar a nota.']
  }.freeze
  FISCAL_LIST_TYPES = {
    'stock_transfer' => ['Abastecimento', 'orange', 'Nota do abastecimento de uma loja.'],
    'b2c_transfer' => ['Transferência', 'purple', 'Nota da transferência entre o estoque de atacado (B2B) e a loja online (B2C).'],
    'remessa' => ['Remessa', 'gray', 'Nota de remessa da transferência ou do abastecimento (a segunda nota do pedido, o N.r).'],
    'colocacao' => ['Colocação', 'blue', 'Nota de remessa da Colocação de estoque (entrada de fornecedor para o Log02 ou o Log03).']
  }.freeze
  FISCAL_LIST_ENVIRONMENTS = { 'producao' => ['Produção', 'green', 'Nota de verdade, com valor fiscal.'],
                               'homologacao' => ['Homologação', 'yellow', 'Nota de teste, sem valor fiscal.'] }.freeze

  def fiscal_note_list_table(list_key, scope)
    list_key == 'logistica' ? logistics_note_table(scope) : finance_note_table(scope)
  end

  # Todas as Notas Fiscais (Finance::AllNotes): Honey, Tiny e entradas. Pedido, recebimento e status do pedido só
  # existem nas notas ligadas a um pedido B2B.
  def finance_note_table(scope)
    all = Finance::AllNotes
    money = ->(value) { number_to_currency(value, unit: 'R$ ', separator: ',', delimiter: '.') }
    today = Date.current
    can_order = screen_can?(:b2b_orders)
    documents = {}
    preload = lambda do |rows|
      documents = all.documents(rows, honey_includes: [{ b2b_order: [:client, :transfer_location, :user, :consultant, { payments: :paid_by }], stock_placement: :stock_entry }])
      ActiveRecord::Associations::Preloader.new(records: rows, associations: :company).call
    end
    order_cell = lambda do |row, note, order|
      if order && can_order
        link_to("##{order.id}", b2b_order_edit_path(order, tab: 'nota', anchor: ('remessaNote' if note.remessa?)), class: 'text-main t mono', data: { tip: 'Abrir a nota no pedido' })
      elsif order && order.sale?
        link_to("##{order.id}", edit_finance_order_path(order, return_to: request.fullpath), class: 'text-main t mono', data: { tip: 'Parcelas e consultor do pedido' })
      elsif order then content_tag(:span, "##{order.id}", class: 'mono')
      elsif note.is_a?(FiscalNote) && note.stock_placement then placement_pn_cell(note.stock_placement.stock_entry, label: "Entrada #{note.stock_placement.stock_entry.number}")
      else row.order_ref.present? ? content_tag(:span, "##{row.order_ref.to_s.delete_prefix('#')}", class: 'mono') : content_tag(:span, '—', class: 'pg-dash')
      end
    end
    map = lambda do |row|
      doc = documents[row.uid]
      note = doc.record
      order = note.b2b_order if row.source == 'honey'
      sale = order if row.doc_kind == 'sale'
      receipt = finance_receipt(sale, today) if sale
      party = if order then b2b_order_destination(order)
              elsif row.source == 'honey' && note.stock_placement then "#{note.stock_placement.label} · #{note.stock_placement.stock_entry.supplier_name}"
              else row.party
              end
      { id: row.uid, record: note, sale: sale, source: row.source, file: doc.xml_available?, num: row.number, serieTxt: "Série #{row.series}", st: row.status,
        tipo: row.doc_kind, origem: row.source, empresa: row.company&.selection_label || '—', amb: row.environment, pedido: order_cell.call(row, note, order),
        dest: party.presence || '—', valor: row.total_value.to_f, pag: row.payment_method.presence || '—', emissao: row.issued_at,
        natureza: row.operation_nature.presence || '—', cfop: row.cfop_summary.presence || '—',
        chave: row.access_key.to_s.scan(/\d{1,4}/).join(' ').presence || '—', protocolo: row.protocol.presence || '—',
        erro: note.is_a?(TinyNote) ? note.xml_error : (note.error_message if note.is_a?(FiscalNote)),
        # Nota cancelada não levou a mercadoria: mostra "Não enviado", mesmo que o pedido já tenha outra nota.
        ost: order ? (row.cancelada? ? 'nao_enviado' : order.status) : '—', rec: receipt ? receipt[:status] : '—',
        recHtml: sale ? finance_receipt_cell(sale, receipt, today) : content_tag(:span, '—', class: 'pg-dash'), recTxt: receipt ? receipt[:text] : '—',
        parcelasTxt: (finance_parcels_text(sale, today) if sale), consultor: sale&.consultant_label || '—', vendedor: sale&.user&.name || '—' }
    end
    none = ->(tip) { { '—' => ['—', 'gray', tip] } }
    order_statuses = b2b_order_statuses.merge('nao_enviado' => ['Não enviado', 'gray', 'Nota cancelada: a mercadoria não saiu com ela (o pedido pode ter outra nota, em outra linha).'])
    open_payments = lambda do |s|
      B2bOrderPayment.pending.joins(:b2b_order).where.not(b2b_orders: { status: :cancelado })
                     .where(b2b_order_id: s.where("fiscal_notes.doc_kind = 'sale'").unscope(:order).select('fiscal_notes.b2b_order_id'))
    end
    companies = Company.order(:trade_name).map { |c| [c.id.to_s, c.trade_name.presence || c.legal_name] }
    label = ->(options) { options.map { |k, v| [k, v[0]] } }

    HoneyQueryTable.new(params, scope: scope, map: map, preload: preload, search: ->(s, text) { all.search(s, text) }, page_size: 50, unit: 'notas', unit1: 'nota',
      sort: { k: :emissao, dir: -1 }, attrs: { st: :status, pag: :payment_method },
      filter_sql: { tipo: all.method(:by_kind), origem: all.method(:by_source), empresa: all.method(:by_company), rec: all.method(:by_receipt), ost: all.method(:by_order_status) },
      sort_sql: { num: 'fiscal_notes.number', valor: 'fiscal_notes.total_value', emissao: 'fiscal_notes.issued_at' },
      cols: [
        { k: :num, label: 'Nº', t: :num, plain: true, main: true, sub: :serieTxt, sort: true },
        { k: :serieTxt, label: 'Série', hide: true, nodetail: true },
        { k: :st, label: 'Situação', t: :status, map: FISCAL_LIST_STATUSES },
        { k: :tipo, label: 'Tipo', t: :status, map: all::KINDS },
        { k: :empresa, label: 'Empresa' },
        { k: :pedido, label: 'Pedido', t: :html, sub: :dest },
        { k: :dest, label: 'Cliente, destino ou fornecedor', hide: true },
        { k: :valor, label: 'Valor da nota', t: :money, sort: true },
        { k: :pag, label: 'Pagamento', t: :status, map: FiscalNote::PAYMENT_LABELS.merge(none.call('Nota sem a forma de pagamento gravada.')), hide: true },
        { k: :recHtml, label: 'Recebimento', t: :html, noexport: true },
        { k: :rec, label: 'Situação do recebimento', t: :status, map: FinanceHelper::FINANCE_RECEIPT_STATUSES.merge(none.call('Só as notas de atacado têm recebimento.')), hide: true, nodetail: true },
        { k: :recTxt, label: 'Resumo das parcelas', hide: true },
        { k: :parcelasTxt, label: 'Parcelas (vencimento, valor, situação)', hide: true },
        { k: :ost, label: 'Status do pedido', t: :status, map: order_statuses.merge(none.call('Nota sem pedido do Honey.')) },
        { k: :consultor, label: 'Consultor', hide: true },
        { k: :vendedor, label: 'Vendedor', hide: true },
        { k: :origem, label: 'Origem', t: :status, map: all::SOURCES, hide: true },
        { k: :amb, label: 'Ambiente', t: :status, map: FISCAL_LIST_ENVIRONMENTS, hide: true },
        { k: :emissao, label: 'Emitida em', t: :dt, sort: true },
        { k: :natureza, label: 'Natureza da operação', hide: true },
        { k: :cfop, label: 'CFOP', hide: true },
        { k: :chave, label: 'Chave de acesso', hide: true },
        { k: :protocolo, label: 'Protocolo de autorização', hide: true }
      ],
      filters: [
        { id: :mes, type: :month, label: 'Mês', tip: 'Mês de emissão da nota. As setas trocam de mês, o calendário escolhe de um dia a outro e no fim da lista dá para ver todos os meses.' },
        { id: :q, type: :search, label: 'Buscar', ph: 'Número, pedido, cliente, empresa ou chave…', tip: 'Procura no número da nota, no pedido, no cliente ou fornecedor, na empresa e na chave de acesso.' },
        { id: :tipo, type: :select, label: 'Tipo', col: :tipo, options: label.call(all::KINDS), all: 'Todos os tipos', tip: 'Atacado, site, abastecimento, transferência, remessa, devolução ou entrada de fornecedor.' },
        { id: :empresa, type: :select, label: 'Empresa', col: :empresa, options: companies, all: 'Todas as empresas', tip: 'Empresa que emitiu a nota (na entrada, a que recebeu).' },
        { id: :status, type: :select, label: 'Situação', col: :st, all: 'Todas as situações', options: label.call(FISCAL_LIST_STATUSES), tip: 'Em que ponto a nota está.' },
        { id: :origem, type: :select, label: 'Origem', col: :origem, all: 'Todas', options: label.call(all::SOURCES), tip: 'Emitida pelo Honey, pelo Tiny ou recebida de um fornecedor.' },
        { id: :ost, type: :select, label: 'Status do pedido', col: :ost, all: 'Todos os status', options: label.call(order_statuses), tip: 'Em que ponto está o pedido, da aprovação no Log02 até a entrega.' },
        { id: :rec, type: :select, label: 'Recebimento', col: :rec, all: 'Todos', options: label.call(FinanceHelper::FINANCE_RECEIPT_STATUSES), tip: 'Só para as notas de atacado: pago, a receber ou vencido.' },
        { id: :amb, type: :select, label: 'Ambiente', col: :amb, server: true, all: 'Produção',
          options: [%w[homologacao Homologação], ['todos', 'Produção e homologação']], tip: 'Produção são as notas com valor fiscal. Homologação são as de teste.' }
      ],
      kpis: [
        { label: 'Notas no filtro', icon: 'fas fa-file-invoice', tone: 'gray', help: 'Todas as notas que a lista mostra.', filtered: true, value: ->(s) { s.count } },
        { label: 'Autorizadas', icon: 'fas fa-circle-check', tone: 'green', help: 'Valem na SEFAZ.', filtered: true, value: ->(s) { s.where(status: :autorizada).count } },
        { label: 'Canceladas', icon: 'fas fa-ban', tone: 'purple', help: 'Autorizadas e depois canceladas.', filtered: true, value: ->(s) { s.where(status: :cancelada).count } },
        { label: 'Valor das notas ativas', icon: 'fas fa-sack-dollar', tone: 'yellow', filtered: true, value: ->(s) { money.call(s.where(status: FiscalNote::ACTIVE_STATUSES).sum(:total_value)) },
          help: 'Soma das notas da lista, de todos os tipos (transferência, remessa e entrada também). Para ver só as vendas, filtre o Tipo. Cancelada, rejeitada e com erro não entram.' },
        { label: 'A receber', icon: 'fas fa-hourglass-half', tone: 'yellow', filtered: true, value: ->(s) { money.call(open_payments.call(s).sum(:amount)) },
          help: 'Parcelas de boleto ainda sem baixa dos pedidos de atacado da lista (vencidas ou não).' },
        { label: 'Vencido', icon: 'fas fa-triangle-exclamation', tone: 'red', filtered: true, value: ->(s) { money.call(open_payments.call(s).where(due_date: ...today).sum(:amount)) },
          help: 'Parcelas sem baixa com o vencimento já passado.' }
      ])
  end

  def logistics_note_table(scope)
    money = ->(value) { number_to_currency(value, unit: 'R$ ', separator: ',', delimiter: '.') }
    can_order = screen_can?(:b2b_orders)
    order_link = lambda do |note|
      order = note.b2b_order
      if can_order
        link_to("##{order.id}", b2b_order_edit_path(order, tab: 'nota', anchor: ('remessaNote' if note.remessa?)), class: 'text-main t mono',
                data: { tip: 'Abrir a nota no pedido' })
      else
        content_tag(:span, "##{order.id}", class: 'mono')
      end
    end
    placement_row = lambda do |note|
      entry = note.stock_placement.stock_entry
      { id: note.id, record: note, num: note.number, serieTxt: "Série #{note.series}", serie: note.series, st: note.status,
        tipo: 'colocacao', empresa: note.company.selection_label, amb: note.environment,
        pedido: placement_pn_cell(entry, label: "Entrada #{entry.number}"),
        dest: "#{note.stock_placement.label} · #{entry.supplier_name}", valor: note.total_value.to_f, pag: note.payment_method.presence || '—',
        emissao: note.issued_at || note.created_at, natureza: note.operation_nature.presence || '—', cfop: note.cfop_summary.presence || '—',
        chave: note.access_key.to_s.scan(/\d{1,4}/).join(' ').presence || '—', protocolo: note.protocol.presence || '—', erro: note.error_message }
    end
    map = lambda do |note|
      next placement_row.call(note) if note.b2b_order_id.nil? && note.stock_placement_id

      order = note.b2b_order
      { id: note.id, record: note, num: note.number, serieTxt: "Série #{note.series}", serie: note.series, st: note.status,
        tipo: note.remessa? ? 'remessa' : order.kind, empresa: note.company.selection_label, amb: note.environment,
        pedido: order_link.call(note),
        dest: b2b_order_destination(order).presence || '—', valor: note.total_value.to_f, pag: note.payment_method.presence || '—',
        emissao: note.issued_at || note.created_at, natureza: note.operation_nature.presence || '—', cfop: note.cfop_summary.presence || '—',
        chave: note.access_key.to_s.scan(/\d{1,4}/).join(' ').presence || '—', protocolo: note.protocol.presence || '—', erro: note.error_message }
    end
    search = lambda do |s, text|
      term = "%#{ActiveRecord::Base.sanitize_sql_like(text.strip.delete_prefix('#'))}%"
      digits = text.gsub(/\D/, '')
      s.left_joins(:company).where('fiscal_notes.number LIKE :t OR fiscal_notes.b2b_order_id LIKE :t OR companies.legal_name LIKE :t OR companies.trade_name LIKE :t' +
                                   (digits.length >= 4 ? ' OR fiscal_notes.access_key LIKE :k' : ''), t: term, k: "%#{digits}%")
    end
    type_sql = lambda do |s, v|
      case v
      when 'remessa' then s.where(role: 'remessa', stock_placement_id: nil)
      when 'colocacao' then s.where.not(stock_placement_id: nil)
      when *B2bOrder.kinds.keys then s.where(role: nil, b2b_orders: { kind: B2bOrder.kinds[v] })
      else s
      end
    end
    active_value = ->(s) { money.call(s.except(:includes).where(status: FiscalNote::ACTIVE_STATUSES).sum(:total_value)) }
    types = FISCAL_LIST_TYPES.slice('stock_transfer', 'b2c_transfer', 'remessa', 'colocacao')

    HoneyQueryTable.new(params, scope: scope, map: map, search: search, page_size: 50, unit: 'notas', unit1: 'nota', sort: { k: :emissao, dir: -1 },
      attrs: { st: :status, empresa: :company_id, pag: :payment_method },
      filter_sql: { tipo: type_sql },
      sort_sql: { num: 'fiscal_notes.number', valor: 'fiscal_notes.total_value', emissao: 'COALESCE(fiscal_notes.issued_at, fiscal_notes.created_at)' },
      cols: [
        { k: :num, label: 'Nº', t: :num, plain: true, main: true, sub: :serieTxt, sort: true },
        { k: :serieTxt, label: 'Série', hide: true, nodetail: true },
        { k: :tipo, label: 'Tipo', t: :status, map: types },
        { k: :st, label: 'Situação', t: :status, map: FISCAL_LIST_STATUSES },
        { k: :empresa, label: 'Empresa' },
        { k: :pedido, label: 'Pedido', t: :html, sub: :dest },
        { k: :dest, label: 'Destino', hide: true },
        { k: :valor, label: 'Valor da nota', t: :money, sort: true },
        { k: :amb, label: 'Ambiente', t: :status, map: FISCAL_LIST_ENVIRONMENTS, hide: true },
        { k: :emissao, label: 'Emitida em', t: :dt, sort: true },
        { k: :natureza, label: 'Natureza da operação', hide: true },
        { k: :cfop, label: 'CFOP', hide: true },
        { k: :chave, label: 'Chave de acesso', hide: true },
        { k: :protocolo, label: 'Protocolo de autorização', hide: true }
      ],
      filters: [
        { id: :mes, type: :month, label: 'Mês', tip: 'Mês de emissão da nota. As setas trocam de mês, o calendário escolhe de um dia a outro e no fim da lista dá para ver todos os meses.' },
        { id: :q, type: :search, label: 'Buscar', ph: 'Número, pedido, empresa ou chave…', tip: 'Procura no número da nota, no pedido, na empresa e na chave de acesso.' },
        { id: :tipo, type: :select, label: 'Tipo', col: :tipo, options: types.map { |k, v| [k, v[0]] }, all: 'Todos os tipos', tip: 'Abastecimento, transferência B2B ⇄ B2C, a nota de remessa ou a remessa da Colocação de estoque.' },
        { id: :status, type: :select, label: 'Situação', col: :st, all: 'Todas as situações', tip: 'Em que ponto a nota está.' },
        { id: :amb, type: :select, label: 'Ambiente', col: :amb, server: true, all: 'Produção',
          options: [%w[homologacao Homologação], ['todos', 'Produção e homologação']], tip: 'Produção são as notas com valor fiscal. Homologação são as de teste.' }
      ],
      kpis: [
        { label: 'Notas no filtro', icon: 'fas fa-file-invoice', tone: 'gray', help: 'Todas as notas que a lista mostra.', filtered: true, value: ->(s) { s.except(:includes).count } },
        { label: 'Autorizadas', icon: 'fas fa-circle-check', tone: 'green', help: 'Valem na SEFAZ.', filtered: true, value: ->(s) { s.except(:includes).where(status: :autorizada).count } },
        { label: 'Canceladas', icon: 'fas fa-ban', tone: 'purple', help: 'Autorizadas e depois canceladas.', filtered: true, value: ->(s) { s.except(:includes).where(status: :cancelada).count } },
        { label: 'Valor das notas ativas', icon: 'fas fa-sack-dollar', tone: 'yellow', filtered: true, value: active_value,
          help: 'Valor total das notas da lista (produtos, frete, seguro e despesas, menos desconto). Cancelada, rejeitada e com erro não entram.' }
      ])
  end
end
