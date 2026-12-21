module StockEntriesHelper
  def stock_money(value) = number_to_currency(value, unit: 'R$ ', separator: ',', delimiter: '.')
  def stock_qty(value) = number_with_delimiter(value.to_i, delimiter: '.')

  # P (abre o painel Subir estoque da entrada) e um N por lado com arquivo (Log02, Log03): a nota de remessa mais
  # recente daquele lado, com o número dentro e na cor da situação, abrindo a nota em Logística › Notas Fiscais.
  # in_panel: na própria tela da Colocação o P abre o modal; nas outras telas, a Colocação com ?abrir=.
  def placement_pn_cell(entry, in_panel: false, label: nil)
    panel = stock_placement_path(entry)
    letters = [link_to('P', in_panel ? panel : stock_placements_path(abrir: entry.id), class: 'pg-pn',
                       data: { tip: "Colocação da NF-e de entrada nº #{entry.number}: abrir o painel Subir estoque", sp_open: (panel if in_panel) }.compact,
                       'aria-label': 'Abrir a colocação')]
    StockPlacement::SIDES.each_key do |side|
      placement = entry.placement(side) or next
      letters << placement_note_letter(entry, placement, in_panel: in_panel)
    end
    group = content_tag(:span, safe_join(letters), class: 'pg-pn-group')
    label ? safe_join([content_tag(:span, label, class: 'num'), group]) : group
  end

  def placement_note_letter(entry, placement, in_panel: false)
    note = placement.fiscal_notes.max_by(&:id)
    side = placement.side.delete_prefix('log').then { |n| "Log#{n}" }
    unless note
      panel = stock_placement_path(entry)
      return link_to('N', in_panel ? panel : stock_placements_path(abrir: entry.id), class: 'pg-pn is-none',
                     data: { tip: "Nota de remessa do #{side}: ainda não gerada. Clique para gerar.", sp_open: (panel if in_panel) }.compact,
                     'aria-label': "Gerar a nota de remessa do #{side}")
    end

    tone, label = B2bOrdersHelper::B2B_NOTE_TONES.fetch(note.status, [note.cancelada? ? 'is-none' : 'is-wait', note.status])
    tip = "Nota de remessa do #{side}: NF-e nº #{note.number}#{' (homologação)' if note.homologacao?}, #{label}. Clique para abrir em Notas Fiscais."
    body = safe_join([content_tag(:span, 'N', class: 'pg-pn-l'), content_tag(:span, note.number, class: 'pg-pn-num')])
    link_to(body, placement_note_list_path(note), class: "pg-pn #{tone} pg-pn--wide", data: { tip: tip, turbo: false }, 'aria-label': "Abrir a nota de remessa do #{side}")
  end

  # A nota em Logística › Notas Fiscais: o filtro já vem no mês, no ambiente e no número dela.
  def placement_note_list_path(note)
    logistics_fiscal_notes_path({ q: note.number, mes: (note.issued_at || note.created_at).strftime('%Y-%m'), tipo: 'colocacao',
                                  amb: ('homologacao' if note.homologacao?) }.compact)
  end

  # Lista das notas de entrada (as duas telas usam a mesma) com a coluna do P e do N. pn: :panel na Colocação
  # (o P abre o modal ali mesmo), :link nas Notas de Entrada (o P leva à Colocação já aberta na nota).
  def stock_entries_table(entries, pn: nil)
    rows = entries.map do |e|
      sides = StockPlacement::SIDES.keys.to_h { |s| [s, e.placement(s)] }
      { id: e.id, record: e, num: e.number, serie: "Série #{e.series}", fornecedor: e.supplier_name.to_s, cnpj: Nfe::Cnpj.format(e.supplier_cnpj),
        empresa: e.company&.trade_name.presence || e.company&.legal_name || '—', emissao: e.issued_at&.to_date, itens: e.items.size,
        pecas: e.pieces, valor: e.total_value.to_f, st: e.status,
        log02: sides['log02'] ? "#{stock_qty(sides['log02'].pieces)} peças" : '—', log03: sides['log03'] ? "#{stock_qty(sides['log03'].pieces)} peças" : '—',
        chave: e.access_key.scan(/\d{1,4}/).join(' '), pn: (placement_pn_cell(e, in_panel: pn == :panel) if pn) }
    end
    HoneyTable.new(params, rows: rows, unit: 'notas', unit1: 'nota', page_size: 25, sort: { k: :emissao, dir: -1 },
      cols: [
        { k: :num, label: 'Nº', t: :num, plain: true, main: true, sub: :serie, sort: true },
        ({ k: :pn, label: 'P / N', t: :html, nodetail: true, noexport: true } if pn),
        { k: :serie, label: 'Série', hide: true, nodetail: true },
        { k: :fornecedor, label: 'Fornecedor', sub: :cnpj, sort: true },
        { k: :cnpj, label: 'CNPJ do fornecedor', hide: true },
        { k: :empresa, label: 'Para' },
        { k: :emissao, label: 'Emissão', t: :d, sort: true },
        { k: :itens, label: 'Itens', t: :qty },
        { k: :pecas, label: 'Peças', t: :qty, sort: true },
        { k: :valor, label: 'Valor da nota', t: :money, sort: true },
        { k: :log02, label: 'Log02' },
        { k: :log03, label: 'Log03' },
        { k: :st, label: 'Colocação', t: :status, map: StockEntry::STATUSES },
        { k: :chave, label: 'Chave de acesso', hide: true }
      ].compact,
      filters: [
        { id: :q, type: :search, label: 'Buscar', ph: 'Número, fornecedor, CNPJ ou chave…', cols: %i[num fornecedor cnpj chave] },
        { id: :st, type: :select, label: 'Colocação', col: :st, all: 'Todas' }
      ],
      kpis: [
        { label: 'Notas de entrada', icon: 'fas fa-file-import', tone: 'blue', help: 'Todas as importadas.', count: rows.size },
        { label: 'Aguardando colocação', icon: 'fas fa-hourglass-half', tone: 'yellow', help: 'Sem CSV do Log02 e do Log03.', col: :st, vals: ['aguardando'] },
        { label: 'Em colocação', icon: 'fas fa-boxes-stacked', tone: 'blue', help: 'Com CSV ou nota, falta terminar.', col: :st, vals: ['em_colocacao'] },
        { label: 'Colocadas', icon: 'fas fa-circle-check', tone: 'green', help: 'Conferência batendo e as remessas autorizadas.', col: :st, vals: ['colocada'] }
      ])
  end
end
