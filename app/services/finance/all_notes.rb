module Finance
  # Todas as notas fiscais emitidas pelo Honey, de qualquer tipo e empresa. Cada linha é uma FiscalNote "de leitura",
  # com o tipo (doc_kind) e o cliente (party) calculados no banco; o registro de verdade vem de .records. Serve à
  # tela, à planilha e aos lotes, com os mesmos filtros.
  class AllNotes
    KINDS = {
      'sale' => ['Atacado', 'blue', 'Nota de venda do atacado.'],
      'site' => ['Site', 'green', 'Nota de um pedido da loja online.'],
      'stock_transfer' => ['Abastecimento', 'orange', 'Nota do abastecimento de uma loja.'],
      'b2c_transfer' => ['Transferência B2B ⇄ B2C', 'purple', 'Nota da transferência entre o estoque de atacado e a loja online.'],
      'transferencia' => ['Transferência', 'purple', 'Nota de transferência entre lojas ou filiais.'],
      'remessa' => ['Remessa', 'gray', 'Nota de remessa (depósito, armazém, conserto).'],
      'colocacao' => ['Colocação', 'blue', 'Nota de remessa da Colocação de estoque.'],
      'devolucao' => ['Devolução', 'orange', 'Nota de devolução de mercadoria.'],
      'avulsa' => ['Avulsa', 'yellow', 'Nota feita na tela Notas Fiscais avulsas, sem pedido de origem.'],
      'outras' => ['Outras', 'gray', 'Nota que não se encaixa nos outros tipos.']
    }.freeze
    ZIP_STATUSES = %w[autorizada cancelada].freeze

    class << self
      def scope(range: nil, environment: 'producao')
        out = FiscalNote.from("(#{notes(range).to_sql}) fiscal_notes").left_joins(:b2b_order)
                        .order('fiscal_notes.issued_at DESC, fiscal_notes.number DESC')
        environment ? out.where(environment: environment) : out
      end

      # A lista com os filtros da URL: mês, ambiente e os da tabela.
      def filtered(params)
        params = params.to_h.stringify_keys
        out = scope(range: month_range(params['mes']), environment: environment(params['amb']))
        out = search(out, params['q']) if params['q'].present?
        out = by_kind(out, params['tipo']) if params['tipo'].present?
        out = by_status(out, params['status']) if params['status'].present?
        out = by_order_status(out, params['ost']) if params['ost'].present?
        out = by_receipt(out, params['rec']) if params['rec'].present?
        out = by_company(out, params['empresa']) if params['empresa'].present?
        out
      end

      def environment(value)
        case value
        when 'todos' then nil
        when 'homologacao' then 'homologacao'
        else 'producao'
        end
      end

      # O mês (o atual quando vazio), o intervalo do calendário ou nil para "todos".
      def month_range(value)
        return nil if value == 'todos'

        HoneyTable.parse_range(value) || begin
          month = HoneyTable.parse_month(value) || Date.current
          month.in_time_zone.all_month
        end
      end

      def by_kind(scope, value) = scope.where('fiscal_notes.doc_kind IN (?)', value.to_s.split(','))
      def by_status(scope, value) = scope.where(status: value.to_s.split(',') & FiscalNote.statuses.keys)
      def by_company(scope, value) = scope.where(company_id: value.to_s.split(','))

      def search(scope, text)
        term = "%#{ActiveRecord::Base.sanitize_sql_like(text.to_s.strip.delete_prefix('#'))}%"
        digits = text.to_s.gsub(/\D/, '')
        sql = 'fiscal_notes.number LIKE :t OR fiscal_notes.b2b_order_id LIKE :t OR fiscal_notes.order_ref LIKE :t OR fiscal_notes.party LIKE :t ' \
              'OR companies.legal_name LIKE :t OR companies.trade_name LIKE :t'
        sql += ' OR fiscal_notes.access_key LIKE :k' if digits.length >= 4
        scope.left_joins(:company).where(sql, t: term, k: "%#{digits}%")
      end

      # Recebimento só existe na venda do atacado feita pelo Honey (é o pedido que tem as parcelas).
      def by_receipt(scope, value, today = Date.current)
        unpaid = 'EXISTS (SELECT 1 FROM b2b_order_payments p WHERE p.b2b_order_id = fiscal_notes.b2b_order_id AND p.paid_at IS NULL%s)'
        overdue = ActiveRecord::Base.sanitize_sql_array([format(unpaid, ' AND p.due_date < ?'), today])
        sales = scope.where("fiscal_notes.doc_kind = 'sale' AND fiscal_notes.b2b_order_id IS NOT NULL")
        case value
        when 'pago' then sales.where("NOT #{format(unpaid, '')}")
        when 'vencido' then sales.where(overdue)
        when 'pendente' then sales.where(format(unpaid, '')).where("NOT #{overdue}")
        else scope
        end
      end

      # Nota cancelada não levou a mercadoria: a linha dela conta como "Não enviado".
      def by_order_status(scope, value)
        values = value.to_s.split(',')
        orders = scope.where.not(b2b_order_id: nil)
        cancelled = FiscalNote.statuses['cancelada']
        order_values = B2bOrder.statuses.values_at(*values).compact
        conds = []
        conds << ActiveRecord::Base.sanitize_sql_array(['fiscal_notes.status = ?', cancelled]) if values.include?('nao_enviado')
        conds << ActiveRecord::Base.sanitize_sql_array(['(fiscal_notes.status <> ? AND b2b_orders.status IN (?))', cancelled, order_values]) if order_values.any?
        conds.any? ? orders.where(conds.join(' OR ')) : scope.none
      end

      # { id => FiscalNote } das linhas dadas, com os arquivos (e o que mais pedir) carregados de uma vez.
      def records(rows, includes: [])
        FiscalNote.with_attached_xml.with_attached_cancel_xml.includes(includes).where(id: rows.map(&:id)).index_by(&:id)
      end

      private

      def notes(range)
        kinds = B2bOrder.kinds
        kind = <<~SQL.squish
          CASE WHEN fiscal_notes.stock_placement_id IS NOT NULL THEN 'colocacao'
               WHEN fiscal_notes.role = 'remessa' THEN 'remessa'
               WHEN operation_natures.purpose = 4 THEN 'devolucao'
               WHEN b2b_orders.kind = #{kinds['sale']} THEN 'sale'
               WHEN b2b_orders.kind = #{kinds['stock_transfer']} THEN 'stock_transfer'
               WHEN b2b_orders.kind = #{kinds['b2c_transfer']} THEN 'b2c_transfer'
               WHEN fiscal_notes.internal_transfer_shipment_id IS NOT NULL THEN 'transferencia'
               WHEN fiscal_notes.order_id IS NOT NULL OR COALESCE(fiscal_notes.shopify_order_name, '') <> '' THEN 'site'
               WHEN operation_natures.kind = 1 THEN 'transferencia'
               WHEN fiscal_notes.standalone = 1 THEN 'avulsa'
               ELSE 'outras' END
        SQL
        out = FiscalNote.unscoped.left_joins(:b2b_order, :nature).joins('LEFT JOIN clients ON clients.id = b2b_orders.client_id').select(
          'fiscal_notes.id AS id', 'fiscal_notes.number AS number',
          'fiscal_notes.series AS series', 'fiscal_notes.status AS status', 'fiscal_notes.environment AS environment',
          'fiscal_notes.company_id AS company_id', "#{kind} AS doc_kind", 'fiscal_notes.total_value AS total_value',
          'COALESCE(fiscal_notes.issued_at, fiscal_notes.created_at) AS issued_at', 'fiscal_notes.access_key AS access_key',
          'fiscal_notes.b2b_order_id AS b2b_order_id', 'fiscal_notes.payment_method AS payment_method',
          'fiscal_notes.operation_nature AS operation_nature', 'fiscal_notes.cfop_summary AS cfop_summary', 'fiscal_notes.protocol AS protocol',
          'COALESCE(clients.responsible_name, fiscal_notes.recipient_name) AS party', 'fiscal_notes.shopify_order_name AS order_ref'
        )
        range ? out.where('COALESCE(fiscal_notes.issued_at, fiscal_notes.created_at) BETWEEN ? AND ?', range.begin, range.end) : out
      end
    end
  end
end
