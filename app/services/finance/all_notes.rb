module Finance
  # Todas as notas fiscais numa consulta só: as emitidas pelo Honey (FiscalNote), as do Tiny (TinyNote) e as de
  # entrada dos fornecedores (StockEntry). Cada linha é uma FiscalNote "de leitura" com as colunas extras:
  #   uid (id da linha: "12", "t12" ou "e12"), source, doc_kind, party e order_ref.
  # O registro de verdade vem de .documents. Serve à tela, à planilha e aos lotes, com os mesmos filtros.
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
      'compra' => ['Entrada', 'yellow', 'Nota do fornecedor, de entrada de mercadoria.'],
      'outras' => ['Outras', 'gray', 'Nota que não se encaixa nos outros tipos.']
    }.freeze
    SOURCES = {
      'honey' => ['Honey', 'yellow', 'Emitida pelo Honey.'],
      'tiny' => ['Tiny', 'blue', 'Emitida pelo Tiny e guardada no Honey.'],
      'entrada' => ['Fornecedor', 'purple', 'XML da nota de compra que subiu em Notas Fiscais de Entrada.']
    }.freeze
    PREFIXES = { 'honey' => '', 'tiny' => 't', 'entrada' => 'e' }.freeze
    ZIP_STATUSES = %w[autorizada cancelada].freeze

    # Uma nota da lista com o registro de verdade por trás (XML, DANFE, detalhes).
    Document = Struct.new(:uid, :source, :record) do
      delegate :number, :series, :access_key, :xml, to: :record
      def cancel_xml = (record.cancel_xml if record.respond_to?(:cancel_xml))
      def xml_available? = record.xml.attached?
      def cancelled? = record.respond_to?(:cancelada?) && record.cancelada?
    end

    class << self
      def scope(range: nil, environment: 'producao')
        union = [honey(range), tiny(range), entries(range)].map { |s| "(#{s.to_sql})" }.join(' UNION ALL ')
        out = FiscalNote.from("(#{union}) fiscal_notes").left_joins(:b2b_order)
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
        out = by_source(out, params['origem']) if params['origem'].present?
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
      def by_source(scope, value) = scope.where('fiscal_notes.source IN (?)', value.to_s.split(','))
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

      # { uid => Document } das linhas dadas, com os arquivos (e o que mais pedir) carregados de uma vez.
      def documents(rows, honey_includes: [])
        by_source = rows.group_by(&:source)
        load = {
          'honey' => ->(ids) { FiscalNote.with_attached_xml.with_attached_cancel_xml.includes(honey_includes).where(id: ids) },
          'tiny' => ->(ids) { TinyNote.with_attached_xml.with_attached_cancel_xml.where(id: ids) },
          'entrada' => ->(ids) { StockEntry.with_attached_xml.where(id: ids) }
        }
        by_source.each_with_object({}) do |(source, list), out|
          load.fetch(source).call(list.map(&:id)).each do |record|
            uid = "#{PREFIXES[source]}#{record.id}"
            out[uid] = Document.new(uid, source, record)
          end
        end
      end

      # A nota pelo id da linha, para baixar o XML ou o DANFE.
      def find(uid)
        match = uid.to_s.match(/\A([te]?)(\d+)\z/) or raise ActiveRecord::RecordNotFound
        source = PREFIXES.key(match[1])
        model = { 'honey' => FiscalNote, 'tiny' => TinyNote, 'entrada' => StockEntry }.fetch(source)
        Document.new(uid.to_s, source, model.find(match[2]))
      end

      private

      # As três partes têm as mesmas colunas, na mesma ordem (o select do Rails descarta textos repetidos: por isso cada NULL tem nome).
      def honey(range)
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
               ELSE 'outras' END
        SQL
        out = FiscalNote.unscoped.left_joins(:b2b_order, :nature).joins('LEFT JOIN clients ON clients.id = b2b_orders.client_id').select(
          'CAST(fiscal_notes.id AS CHAR) AS uid', "'honey' AS source", 'fiscal_notes.id AS id', 'fiscal_notes.number AS number',
          'fiscal_notes.series AS series', 'fiscal_notes.status AS status', 'fiscal_notes.environment AS environment',
          'fiscal_notes.company_id AS company_id', "#{kind} AS doc_kind", 'fiscal_notes.total_value AS total_value',
          'COALESCE(fiscal_notes.issued_at, fiscal_notes.created_at) AS issued_at', 'fiscal_notes.access_key AS access_key',
          'fiscal_notes.b2b_order_id AS b2b_order_id', 'fiscal_notes.payment_method AS payment_method',
          'fiscal_notes.operation_nature AS operation_nature', 'fiscal_notes.cfop_summary AS cfop_summary', 'fiscal_notes.protocol AS protocol',
          'clients.responsible_name AS party', 'fiscal_notes.shopify_order_name AS order_ref'
        )
        range ? out.where('COALESCE(fiscal_notes.issued_at, fiscal_notes.created_at) BETWEEN ? AND ?', range.begin, range.end) : out
      end

      # A mesma nota pode estar no Tiny e no Honey (emitida ou de entrada): vale a do Honey.
      def tiny(range)
        out = TinyNote.unscoped.select(
          "CONCAT('t', tiny_notes.id)", "'tiny'", 'tiny_notes.id', 'tiny_notes.number', 'tiny_notes.series', 'tiny_notes.status',
          "#{FiscalNote.environments['producao']} AS environment", 'tiny_notes.company_id', 'tiny_notes.kind', 'tiny_notes.total_value', 'tiny_notes.issued_at',
          'tiny_notes.access_key', 'NULL AS b2b_order_id', 'tiny_notes.payment_method', 'tiny_notes.operation_nature', 'tiny_notes.cfop_summary', 'tiny_notes.protocol',
          'tiny_notes.customer_name', 'tiny_notes.order_number'
        ).where('NOT EXISTS (SELECT 1 FROM fiscal_notes f WHERE f.access_key = tiny_notes.access_key)')
                      .where('NOT EXISTS (SELECT 1 FROM stock_entries s WHERE s.access_key = tiny_notes.access_key)')
        range ? out.where(issued_at: range) : out
      end

      def entries(range)
        date = 'COALESCE(stock_entries.issued_at, stock_entries.created_at)'
        out = StockEntry.unscoped.select(
          "CONCAT('e', stock_entries.id)", "'entrada'", 'stock_entries.id', 'stock_entries.number', 'COALESCE(stock_entries.series, 1)',
          "#{FiscalNote.statuses['autorizada']} AS status", "#{FiscalNote.environments['producao']} AS environment", 'stock_entries.company_id', "'compra'",
          'stock_entries.total_value', date, 'stock_entries.access_key', 'NULL AS b2b_order_id', 'NULL AS payment_method', 'stock_entries.nature_text', 'NULL AS cfop_summary', 'NULL AS protocol',
          'stock_entries.supplier_name', 'NULL AS order_ref'
        )
        range ? out.where("#{date} BETWEEN ? AND ?", range.begin, range.end) : out
      end
    end
  end
end
