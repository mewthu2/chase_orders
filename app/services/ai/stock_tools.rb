module Ai
  # Ferramentas do Agente de Estoque (function calling). Tudo só leitura:
  #   - estoque_correios: saldo no Correios Log02 (B2B) ou Log03 (B2C), SKU a SKU, descontando o que já está reservado
  #     pelos pedidos que ainda não foram criados lá (StockReservation). Sem SKU nem filtro varre o cadastro inteiro
  #     (~4.500 SKUs em paralelo, ~1–2 min) e guarda a foto por SNAPSHOT_TTL.
  #   - reservas_pendentes: os pedidos que ainda não viraram pedido no Correios e reservam estoque.
  #   - consultar_banco: SELECT livre nas tabelas de estoque e movimentação do Honey (lista TABLES), numa transação
  #     só leitura e com tempo máximo.
  #   - gerar_arquivo: planilha (xlsx/csv) ou PDF de um conjunto de dados que uma ferramenta devolveu (ou de linhas
  #     que a IA montou). O arquivo vai anexado à resposta.
  # Cada consulta tabular vira um "conjunto" (id ds1, ds2…) guardado no cache por DATASET_TTL, para a planilha sair
  # com todas as linhas mesmo quando a IA só viu a prévia. O resultado de cada ferramenta volta em JSON (limitado).
  class StockTools
    MAX_JSON = 16_000
    PREVIEW = 40
    MAX_ROWS = 20_000
    THREADS = 16
    CORREIOS_TIMEOUT = 15
    SNAPSHOT_TTL = 10.minutes
    DATASET_TTL = 6.hours
    QUERY_TIMEOUT_MS = 20_000
    ACCOUNTS = { 'b2b' => 'Correios Log02 (B2B / atacado)', 'b2c' => 'Correios Log03 (B2C / site)' }.freeze

    # Tabelas liberadas para consultar_banco: modelo e o que guardam (as colunas e enums saem do próprio modelo).
    TABLES = {
      'products' => ['Product', 'Cadastro dos produtos/variantes (sku, shopify_product_name, option1 = tamanho, option2 = variação, price, cost, ncm, tags). ' \
                                'As colunas stock_* são estoques antigos das lojas, não o Correios.'],
      'stock_reservations' => ['StockReservation', 'Itens de pedidos que AINDA NÃO foram criados no Correios Log e já reservam estoque. ' \
                                                   'account: b2b = Log02, b2c = Log03. tiny_order_id "H166" = pedido do Honey b2b_orders.id 166. ' \
                                                   'source: sale (atacado), stock_transfer (abastecimento lojas), b2c_transfer (B2B→B2C), b2c_orders (site), b2c_to_b2b.'],
      'stock_reservation_refreshes' => ['StockReservationRefresh', 'Quando as reservas foram atualizadas pela última vez, por account.'],
      'b2b_orders' => ['B2bOrder', 'Pedidos do Honey que saem do Log02: kind sale (atacado), stock_transfer (abastecimento das lojas), ' \
                                   'b2c_transfer (transferência B2B↔B2C, transfer_direction). correios_order_id vazio = ainda não criado no Correios; ' \
                                   'xml_sent_at = XML enviado; tracking_code = rastreio. client_id → clients; transfer_location_id → transfer_locations.'],
      'b2b_order_items' => ['B2bOrderItem', 'Itens dos pedidos b2b_orders (sku, quantity, price, discount).'],
      'clients' => ['Client', 'Clientes do atacado (business_name, responsible_name, registration = CNPJ/CPF, cidade/UF).'],
      'transfer_locations' => ['TransferLocation', 'Lojas/destinos dos abastecimentos (stock_transfer).'],
      'stock_entries' => ['StockEntry', 'Notas fiscais de ENTRADA de mercadoria (compra de fornecedor): número, fornecedor, emissão, valores.'],
      'stock_entry_items' => ['StockEntryItem', 'Itens das notas de entrada (sku, quantity, unit_price, total).'],
      'stock_placements' => ['StockPlacement', 'Colocação de uma nota de entrada nos depósitos: side log02 ou log03; items é JSON [{"sku":..,"estoque":..}].'],
      'stock_withdrawals' => ['StockWithdrawal', 'Retiradas de estoque das lojas (Shopify): reason, withdrawal_date, status.'],
      'stock_withdrawal_items' => ['StockWithdrawalItem', 'Itens das retiradas: product_id, location_id (loja), quantity, available_before, withdrawn_at.'],
      'stock_corrections' => ['StockCorrection', 'Correções/inventários de estoque das lojas: correction_date, reason, location, status.'],
      'stock_correction_items' => ['StockCorrectionItem', 'Itens das correções: product_id, stock_before → corrected_stock, needs_correction, executed.'],
      'internal_transfers' => ['InternalTransfer', 'Transferências entre lojas: destination_location_id, approval_status.'],
      'internal_transfer_shipments' => ['InternalTransferShipment', 'Remessas das transferências, uma por loja de origem (origin_location_id), com status e datas.'],
      'internal_transfer_items' => ['InternalTransferItem', 'Itens das remessas: product_id, quantity, status.'],
      'locations' => ['Location', 'Lojas (locations da Shopify): name, slug.'],
      'orders' => ['Order', 'Pedidos do site/lojas vindos da Shopify (saem do Log03 quando são do site): location_id, tiny_order_id, shopify_creation_date, total.'],
      'order_items' => ['OrderItem', 'Itens dos pedidos orders (sku, quantity, price, canceled).'],
      'order_pdvs' => ['OrderPdv', 'Vendas no PDV das lojas físicas.'],
      'order_pdv_items' => ['OrderPdvItem', 'Itens das vendas do PDV (sku, quantity, price).']
    }.freeze
    # Mesmo sem estas palavras a consulta roda numa transação só leitura, dentro de um SELECT * FROM (…): é só
    # para recusar cedo e com uma mensagem clara.
    BLOCKED_SQL = /\b(insert|update|delete|create|alter|drop|truncate|rename|grant|revoke|call|handler|lock|unlock|
                    set|commit|rollback|savepoint|prepare|execute|deallocate|outfile|dumpfile|load_file|sleep|benchmark|get_lock|
                    information_schema|performance_schema|mysql|sys)\b/xi
    FILE_FORMATS = %w[xlsx csv pdf].freeze

    DEFINITIONS = [
      { name: 'estoque_correios',
        description: 'Saldo no estoque do Correios Log, consultado na hora, SKU a SKU. Para cada SKU: total no Correios, reservado pelo ' \
                     'Correios (pedidos já criados lá e ainda não expedidos), disponível no Correios, reservado no Honey (pedidos que ' \
                     'AINDA NÃO foram criados no Correios) e o disponível real (disponível no Correios − reservado no Honey). Sem skus ' \
                     'nem filtro, varre todo o cadastro (demora 1–2 minutos; a foto fica guardada 10 minutos). Devolve totais, uma ' \
                     'prévia e o id do conjunto para gerar_arquivo.',
        parameters: { type: 'object', additionalProperties: false, required: %w[conta skus filtro so_com_saldo],
                      properties: {
                        conta: { type: 'string', enum: %w[b2b b2c], description: 'b2b = Correios 02 / Log02 (atacado); b2c = Correios 03 / Log03 (site).' },
                        skus: { type: 'array', items: { type: 'string' }, description: 'SKUs exatos (ex.: TAI-1435-P). Vazio = usar o filtro ou todo o cadastro.' },
                        filtro: { type: 'string', description: 'Trecho do SKU ou do nome do produto (ex.: TAI-1435, "legging"). Vazio = sem filtro.' },
                        so_com_saldo: { type: 'boolean', description: 'true: só os SKUs com algo no Correios ou reservado no Honey (padrão para listas grandes).' }
                      } } },
      { name: 'reservas_pendentes',
        description: 'Pedidos que ainda não foram criados no Correios Log e já reservam estoque (o que o disponível real desconta), ' \
                     'item a item: pedido, cliente/destino, data, origem, SKU e quantidade.',
        parameters: { type: 'object', additionalProperties: false, required: %w[conta sku],
                      properties: {
                        conta: { type: 'string', enum: %w[b2b b2c], description: 'b2b = Log02; b2c = Log03.' },
                        sku: { type: 'string', description: 'Só deste SKU ou trecho de SKU. Vazio = todos.' }
                      } } },
      { name: 'consultar_banco',
        description: 'Consulta livre (um SELECT do MySQL 8) no banco do Honey, só nas tabelas de estoque e movimentação descritas no ' \
                     'prompt. Só leitura; até 20 mil linhas e 20 segundos. Use para entradas, retiradas, correções, transferências, ' \
                     'pedidos de atacado/abastecimento, vendas, cadastro de produtos e reservas. Devolve as colunas, uma prévia e o id ' \
                     'do conjunto para gerar_arquivo.',
        parameters: { type: 'object', additionalProperties: false, required: %w[sql titulo],
                      properties: {
                        sql: { type: 'string', description: 'Um único SELECT (ou WITH … SELECT). Dê nomes claros em português às colunas (AS `Quantidade`).' },
                        titulo: { type: 'string', description: 'Título curto do que a consulta traz (vira o nome da planilha).' }
                      } } },
      { name: 'gerar_arquivo',
        description: 'Gera uma planilha (xlsx ou csv) ou um PDF para a pessoa baixar, anexado à sua resposta. Use o id de um ' \
                     'conjunto devolvido por outra ferramenta (sai com TODAS as linhas, não só a prévia) ou mande as linhas montadas por você.',
        parameters: { type: 'object', additionalProperties: false, required: %w[formato titulo conjunto colunas linhas observacao],
                      properties: {
                        formato: { type: 'string', enum: FILE_FORMATS },
                        titulo: { type: 'string', description: 'Título do arquivo (vira o nome e o cabeçalho).' },
                        conjunto: { type: 'string', description: 'Id do conjunto (ex.: ds1). Vazio quando mandar colunas e linhas.' },
                        colunas: { type: 'array', items: { type: 'string' }, description: 'Com conjunto: só estas colunas, nesta ordem (vazio = todas). Sem conjunto: os cabeçalhos.' },
                        linhas: { type: 'array', items: { type: 'array', items: { type: %w[string number boolean null] } }, description: 'Sem conjunto: as linhas. Com conjunto: vazio.' },
                        observacao: { type: 'string', description: 'Linha de observação no topo do PDF (ex.: o critério usado). Pode ficar vazia.' }
                      } } }
    ].freeze

    def self.openai_tools = DEFINITIONS.map { |d| { type: 'function', function: d } }
    def self.tool?(name) = DEFINITIONS.any? { |d| d[:name] == name.to_s }

    # Esquema das tabelas liberadas, para o prompt: colunas com tipo e os enums de cada modelo.
    def self.schema_text
      TABLES.map do |table, (model_name, about)|
        model = model_name.safe_constantize
        cols = model ? model.columns.map { |c| "#{c.name} #{c.sql_type}" }.join(', ') : '?'
        enums = model ? model.defined_enums.map { |attr, map| "#{attr}: #{map.map { |k, v| "#{v}=#{k}" }.join(' ')}" } : []
        "- #{table}: #{about}\n  colunas: #{cols}#{"\n  enums (valor gravado=nome): #{enums.join('; ')}" if enums.any?}"
      end.join("\n")
    rescue StandardError => e
      "(não consegui ler o esquema: #{e.message})"
    end

    attr_reader :files

    def initialize(user)
      @user = user
      @datasets = {} # os conjuntos desta resposta (o cache guarda para as próximas)
      @files = [] # { io:, filename:, content_type: }, anexados à resposta (Ai::StockChat#attach_files)
    end

    def call(name, args)
      result = case name
               when 'estoque_correios' then correios_stock(args)
               when 'reservas_pendentes' then reservations(args)
               when 'consultar_banco' then query(args)
               when 'gerar_arquivo' then make_file(args)
               else { erro: "Ferramenta desconhecida: #{name}" }
               end
      json = result.to_json
      json.size > MAX_JSON ? "#{json.first(MAX_JSON)}… (cortado: use o conjunto para ver tudo)" : json
    rescue StandardError => e
      Rails.logger.warn("[Ai::StockTools] #{name}: #{e.class} #{e.message}")
      { erro: "#{e.class.name.demodulize}: #{e.message.truncate(300)}" }.to_json
    end

    # ---- estoque no Correios ----

    STOCK_COLUMNS = ['SKU', 'Produto', 'Tamanho', 'Variação', 'Total no Correios', 'Reservado no Correios', 'Disponível no Correios',
                     'Reservado (pedidos não criados no Correios)', 'Disponível real'].freeze

    def correios_stock(args)
      account = ACCOUNTS.key?(args['conta'].to_s) ? args['conta'].to_s : 'b2b'
      skus = Array(args['skus']).map { |s| s.to_s.strip.upcase }.compact_blank.uniq
      filter = args['filtro'].to_s.strip
      only_balance = args.key?('so_com_saldo') ? args['so_com_saldo'] : skus.empty?

      products = product_scope(skus, filter)
      list = skus.presence || products.pluck(:sku).map { |s| s.to_s.strip.upcase }.compact_blank.uniq
      return { erro: 'Nenhum SKU encontrado com esse filtro no cadastro do Honey.' } if list.empty?

      full = skus.empty? && filter.empty?
      stocks, taken_at = full ? full_snapshot(account, list) : [fetch_stocks(list, account), Time.current]
      names = Product.where(sku: list).pluck(:sku, :shopify_product_name, :option1, :option2).to_h { |s, *rest| [s.to_s.upcase, rest] }
      reserved = StockReservation.where(account:, sku: list).group(:sku).sum(:quantity).transform_keys(&:upcase).transform_values { |q| q.ceil }

      failed = []
      rows = list.filter_map do |sku|
        s = stocks[sku]
        if s.nil?
          failed << sku
          next
        end

        honey = reserved[sku].to_i
        next if only_balance && s[:total].zero? && s[:disponivel].zero? && honey.zero?

        name, opt1, opt2 = names[sku]
        [sku, name, opt1, opt2, s[:total], s[:reservado], s[:disponivel], honey, s[:disponivel] - honey]
      end.sort_by { |r| [-r[8], r[0]] }

      dataset = store_dataset("Estoque #{ACCOUNTS[account]}", STOCK_COLUMNS, rows)
      { conjunto: dataset, estoque: ACCOUNTS[account], consultado_em: time(taken_at), skus_consultados: list.size, linhas: rows.size,
        totais: { total_no_correios: rows.sum { |r| r[4] }, reservado_no_correios: rows.sum { |r| r[5] }, disponivel_no_correios: rows.sum { |r| r[6] },
                  reservado_no_honey: rows.sum { |r| r[7] }, disponivel_real: rows.sum { |r| r[8] },
                  skus_com_disponivel_real_negativo: rows.count { |r| r[8].negative? } },
        sem_resposta_do_correios: failed.size.positive? ? { total: failed.size, exemplos: failed.first(20) } : nil,
        colunas: STOCK_COLUMNS, previa: rows.first(PREVIEW) }.compact
    end

    def product_scope(skus, filter)
      scope = Product.where.not(sku: [nil, ''])
      return scope.where(sku: skus) if skus.any?
      return scope if filter.empty?

      like = "%#{Product.sanitize_sql_like(filter)}%"
      scope.where('products.sku LIKE :q OR products.shopify_product_name LIKE :q', q: like)
    end

    # Foto do cadastro inteiro, guardada por SNAPSHOT_TTL (a varredura leva 1–2 minutos).
    def full_snapshot(account, list)
      key = "ai_stock:snapshot:#{account}"
      cached = Rails.cache.read(key)
      missing = cached ? list - cached[:stocks].keys : list
      return [cached[:stocks], cached[:at]] if cached && missing.empty?

      # Na foto guardada, só busca o que faltou (SKU novo ou que o Correios não respondeu da outra vez).
      stocks = (cached ? cached[:stocks] : {}).merge(fetch_stocks(missing, account))
      at = cached ? cached[:at] : Time.current
      Rails.cache.write(key, { stocks: stocks.compact, at: }, expires_in: SNAPSHOT_TTL) unless cached && stocks.compact.size == cached[:stocks].size
      [stocks, at]
    end

    # SKU => { total:, reservado:, disponivel: } (nil quando o Correios não respondeu). Em lotes de THREADS; as threads
    # só fazem HTTP.
    def fetch_stocks(skus, account)
      skus.each_slice(THREADS).each_with_object({}) do |slice, acc|
        slice.map { |sku| [sku, Thread.new { correios_one(sku, account) }] }.each { |sku, thread| acc[sku] = thread.value }
      end
    end

    def correios_one(sku, account)
      2.times do
        response = Correios::Orders.get_stock(ERB::Util.url_encode(sku), from_tiny2: account == 'b2b', timeout: CORREIOS_TIMEOUT)
        if response.respond_to?(:code) && response.code.to_i == 200
          body = JSON.parse(response.body.to_s)
          return { total: body['total'].to_i, reservado: body['reservado'].to_i, disponivel: body['disponivel'].to_i }
        end
        return { total: 0, reservado: 0, disponivel: 0 } if response.respond_to?(:code) && response.code.to_i == 404 # não existe lá
      rescue StandardError, Timeout::Error => e
        Rails.logger.warn("[Ai::StockTools] estoque #{sku}: #{e.class} #{e.message}")
      end
      nil
    end

    # ---- reservas ----

    RESERVATION_COLUMNS = ['Pedido', 'Origem', 'Cliente / destino', 'Data do pedido', 'Número e-commerce', 'SKU', 'Produto', 'Quantidade'].freeze

    def reservations(args)
      account = ACCOUNTS.key?(args['conta'].to_s) ? args['conta'].to_s : 'b2b'
      scope = StockReservation.where(account:)
      scope = scope.where('sku LIKE ?', "%#{StockReservation.sanitize_sql_like(args['sku'].to_s.strip.upcase)}%") if args['sku'].present?
      list = scope.order(:order_date, :tiny_order_id, :sku).limit(MAX_ROWS).to_a
      names = Product.where(sku: list.map(&:sku).uniq).pluck(:sku, :shopify_product_name).to_h { |s, n| [s.to_s.upcase, n] }
      labels = StockReservationPriority::SOURCES.transform_values { |d| d[:label] }
      rows = list.map do |r|
        order = r.tiny_order_id.to_s.start_with?(B2bOrder::RESERVATION_PREFIX) ? "Honey ##{r.tiny_order_id.delete_prefix(B2bOrder::RESERVATION_PREFIX)}" : "Tiny #{r.tiny_order_number.presence || r.tiny_order_id}"
        [order, labels[r.source] || r.source, r.customer_name, r.order_date && I18n.l(r.order_date), r.ecommerce_number, r.sku, names[r.sku], r.quantity.to_f.round(3) % 1 == 0 ? r.quantity.to_i : r.quantity.to_f]
      end
      refresh = StockReservationRefresh.find_by(account: StockReservationRefresh.accounts[account]) rescue nil
      dataset = store_dataset("Reservas #{ACCOUNTS[account]}", RESERVATION_COLUMNS, rows)
      { conjunto: dataset, estoque: ACCOUNTS[account], atualizado_em: refresh&.last_refreshed_at && time(refresh.last_refreshed_at),
        pedidos: rows.map(&:first).uniq.size, itens: rows.size, pecas: rows.sum { |r| r[7].to_f }.round,
        por_origem: rows.group_by { |r| r[1] }.transform_values { |l| { pedidos: l.map(&:first).uniq.size, pecas: l.sum { |r| r[7].to_f }.round } },
        colunas: RESERVATION_COLUMNS, previa: rows.first(PREVIEW) }.compact
    end

    # ---- consulta livre ----

    def query(args)
      sql = args['sql'].to_s.strip.sub(/;\s*\z/, '')
      return { erro: 'Mande um SELECT.' } unless sql.match?(/\A\s*(select|with)\b/i)
      return { erro: 'Só um comando por vez, sem ";" no meio.' } if sql.include?(';')
      bare = sql.gsub(/'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*"/, "''") # sem os textos entre aspas
      return { erro: 'Só leitura: tire os comandos de escrita/sistema da consulta.' } if bare.gsub(/`[^`]*`/, '``').match?(BLOCKED_SQL)

      unknown = referenced_tables(bare) - TABLES.keys
      return { erro: "Tabela não liberada: #{unknown.join(', ')}. Use só: #{TABLES.keys.join(', ')}." } if unknown.any?

      result = read_only { |conn| conn.select_all("SELECT * FROM (#{sql}) AS consulta LIMIT #{MAX_ROWS + 1}") }
      columns = result.columns
      rows = result.rows.map { |r| r.map { |v| plain(v) } }
      cut = rows.size > MAX_ROWS
      rows = rows.first(MAX_ROWS)
      dataset = store_dataset(args['titulo'].presence || 'Consulta', columns, rows)
      { conjunto: dataset, linhas: rows.size, cortado_em: cut ? MAX_ROWS : nil, colunas: columns, previa: rows.first(PREVIEW) }.compact
    rescue ActiveRecord::StatementInvalid => e
      { erro: "O banco recusou a consulta: #{e.cause&.message || e.message}".truncate(400) }
    end

    # Tabelas do banco citadas na consulta: qualquer palavra que seja o nome de uma tabela existente (pega também
    # "FROM a, b" e subconsultas). Nome de tabela que não existe o próprio banco recusa.
    def referenced_tables(sql)
      words = sql.scan(/`([^`]+)`|\b([A-Za-z_][\w$]*)\b/).map { |quoted, word| (quoted || word).downcase }.uniq
      words & self.class.db_tables
    end

    def self.db_tables = @db_tables ||= ActiveRecord::Base.connection.tables.map(&:downcase)

    # Transação só leitura do MySQL. Se já houver uma aberta (START TRANSACTION fecharia a de fora), roda dentro dela:
    # a consulta vai embrulhada num SELECT * FROM (…), que não escreve.
    def read_only
      ActiveRecord::Base.connection_pool.with_connection do |conn|
        own = !conn.transaction_open?
        conn.execute("SET SESSION max_execution_time = #{QUERY_TIMEOUT_MS}")
        conn.execute('START TRANSACTION READ ONLY') if own
        yield conn
      ensure
        conn.execute('ROLLBACK') rescue nil if own
        conn.execute('SET SESSION max_execution_time = 0') rescue nil
      end
    end

    def plain(value)
      case value
      when BigDecimal then value.frac.zero? ? value.to_i : value.to_f
      when Time, DateTime, ActiveSupport::TimeWithZone then I18n.l(value.in_time_zone, format: '%d/%m/%Y %H:%M')
      when Date then I18n.l(value)
      when String then value.encode('UTF-8', invalid: :replace, undef: :replace)
      else value
      end
    end

    # ---- arquivos ----

    def make_file(args)
      format = FILE_FORMATS.include?(args['formato'].to_s) ? args['formato'].to_s : 'xlsx'
      title = args['titulo'].to_s.strip.presence || 'Estoque'
      if args['conjunto'].present?
        id = args['conjunto'].to_s.strip
        data = @datasets[id] || Rails.cache.read(dataset_key(id))
        return { erro: "O conjunto #{args['conjunto']} expirou ou não existe: rode a consulta de novo e use o id novo." } unless data

        columns, rows = pick_columns(data[:columns], data[:rows], Array(args['colunas']).map(&:to_s).compact_blank)
      else
        columns = Array(args['colunas']).map(&:to_s)
        rows = Array(args['linhas']).map { |r| Array(r) }
        return { erro: 'Mande um conjunto ou as colunas e as linhas.' } if columns.empty?
      end

      file = StockFile.new(title:, columns:, rows:, note: args['observacao'].to_s.strip.presence, author: @user.name)
      body = file.render(format)
      @files << { io: StringIO.new(body), filename: file.filename(format), content_type: StockFile::TYPES.fetch(format) }
      { ok: true, arquivo: file.filename(format), linhas: rows.size, colunas: columns.size,
        aviso: 'O arquivo vai anexado à sua resposta, com botão para baixar. Não escreva link nem caminho.' }
    end

    def pick_columns(columns, rows, wanted)
      return [columns, rows] if wanted.empty?

      index = wanted.filter_map { |w| columns.index(w) || columns.index { |c| c.to_s.casecmp?(w) } }
      return [columns, rows] if index.empty?

      [index.map { |i| columns[i] }, rows.map { |r| index.map { |i| r[i] } }]
    end

    private

    def store_dataset(title, columns, rows)
      seq = Rails.cache.increment("ai_stock:seq:#{@user.id}", 1, expires_in: DATASET_TTL) || (@datasets.size + 1)
      id = "ds#{seq}"
      @datasets[id] = { title:, columns:, rows: }
      Rails.cache.write(dataset_key(id), @datasets[id], expires_in: DATASET_TTL)
      id
    end

    def dataset_key(id) = "ai_stock:dataset:#{@user.id}:#{id}"

    def time(value) = value && I18n.l(value.in_time_zone, format: '%d/%m/%Y %H:%M')
  end
end
