module Ai
  # Ferramentas do Agente Especialista do Honey (function calling). Tudo só leitura:
  #   - estoque_correios: saldo no Correios Log02 (B2B) ou Log03 (B2C), SKU a SKU, descontando o que já está reservado
  #     pelos pedidos que ainda não foram criados lá (StockReservation), com a escadinha de reservas (disponível para
  #     cada origem) e o que vai para o site. Sem SKU nem filtro varre o cadastro inteiro (~4.500 SKUs em paralelo,
  #     ~1–2 min) e guarda a foto por SNAPSHOT_TTL.
  #   - estoque_lojas: saldo das lojas físicas (locations da Shopify).
  #   - historico_sku: tudo o que aconteceu com um SKU (entradas, colocação, atacado/abastecimento, reservas, vendas,
  #     PDV, retiradas, correções e transferências), numa linha do tempo.
  #   - reservas_pendentes: os pedidos que ainda não viraram pedido no Correios e reservam estoque.
  #   - consultar_banco: SELECT livre em qualquer tabela do Honey (menos as de BLOCKED_TABLES e as colunas sensíveis),
  #     numa transação só leitura e com tempo máximo. descrever_tabelas mostra as colunas, enums e para que serve.
  #   - manual_do_honey: as telas, a ajuda de cada uma e as regras de negócio (Ai::HoneyManual).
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

    # Tabelas de estoque e movimentação, descritas em detalhe no prompt (as colunas e enums saem do próprio modelo). As
    # outras tabelas do Honey também podem ser consultadas: a IA vê a lista e pede os detalhes em descrever_tabelas.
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
      'stock_corrections' => ['StockCorrection', 'Correções/inventários de estoque das lojas: correction_date, reason (texto livre), location (slug da loja: ' \
                                                 'locations.slug; location_id costuma estar VAZIO, então junte por stock_corrections.location = locations.slug), status pending/executed. ' \
                                                 'deleted_at preenchido = APAGADA: sempre filtre deleted_at IS NULL.'],
      'stock_correction_items' => ['StockCorrectionItem', 'Itens das correções: product_id, stock_before → corrected_stock, needs_correction, executed.'],
      'internal_transfers' => ['InternalTransfer', 'Transferências entre lojas: destination_location_id, approval_status.'],
      'internal_transfer_shipments' => ['InternalTransferShipment', 'Remessas das transferências, uma por loja de origem (origin_location_id), com status e datas.'],
      'internal_transfer_items' => ['InternalTransferItem', 'Itens das remessas: product_id, quantity, status.'],
      'locations' => ['Location', 'Lojas (locations da Shopify): name, slug.'],
      'orders' => ['Order', 'TODAS as vendas da Shopify: do site E das lojas físicas (o caixa/PDV das lojas é o Shopify POS). location_id → locations: ' \
                            '"Correios Log +" = site (sai do Log03); as outras = venda no caixa daquela loja. Data da venda = shopify_creation_date. ' \
                            'Campos: tiny_order_id, total.'],
      'order_items' => ['OrderItem', 'Itens das vendas orders (sku, quantity, price; canceled = item cancelado, não conte).'],
      'order_pdvs' => ['OrderPdv', 'PDV próprio do Honey, quase sem uso (poucos registros). NÃO é aqui que estão as vendas das lojas: use orders.'],
      'order_pdv_items' => ['OrderPdvItem', 'Itens do PDV próprio do Honey (quase sem uso; vendas das lojas estão em orders/order_items).'],
      'stock_reservation_priorities' => ['StockReservationPriority', 'Escadinha de reservas: degrau (level, 1 = mais prioritário) de cada origem. Sem linha = degrau padrão.'],
      'stock_sync_failures' => ['StockSyncFailure', 'SKUs que falharam na sincronização Correios Log03 → Shopify (stage correios/shopify/lote), por attempt.'],
      'fiscal_notes' => ['FiscalNote', 'NF-e emitidas pelo Honey: venda/abastecimento/transferência (b2b_order_id), pedido do site (order_id), ' \
                                       'remessa da colocação (stock_placement_id), transferência entre lojas (internal_transfer_shipment_id). ' \
                                       'Use environment = 1 (produção) e status = 2 (autorizada) para o que vale.'],
      'attempts' => ['Attempt', 'Cada tentativa das rotinas (criação no Correios, nota, XML, rastreio, sincronização de estoque). TABELA GRANDE: ' \
                                'sempre filtre por kinds, tiny_order_id/b2b_order_id ou created_at. kinds sync_correios_stock = sincronização de estoque com a Shopify.'],
      'b2b_catalogs' => ['B2bCatalog', 'Catálogos do atacado (link público para o lojista montar encomenda).'],
      'b2b_catalog_variants' => ['B2bCatalogVariant', 'Tamanhos dos catálogos: available = Log02 − reservas, gravado de hora em hora; availability (até 5 = pouco).']
    }.freeze
    # Fora da consulta livre: credenciais, conversas de outras pessoas com os agentes e arquivos internos.
    BLOCKED_TABLES = %w[api_users ai_chat_messages active_storage_blobs active_storage_attachments active_storage_variant_records
                        whatsapp_connections table_column_preferences ar_internal_metadata schema_migrations].freeze
    # Colunas que nunca saem (senha, token, chave): a consulta que citar uma delas, ou pedir * numa tabela que tenha, é recusada.
    SENSITIVE_COLUMN = /password|token|secret|digest|otp|provider_key|instance_key|pix_key|api_key|private_key/i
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
        parameters: { type: 'object', additionalProperties: false, required: %w[conta skus filtro so_com_saldo para_origem],
                      properties: {
                        conta: { type: 'string', enum: %w[b2b b2c], description: 'b2b = Correios 02 / Log02 (atacado); b2c = Correios 03 / Log03 (site).' },
                        para_origem: { type: 'string', enum: [''] + StockReservationPriority::SOURCES.keys,
                                       description: 'Opcional: acrescenta a coluna "Disponível para <origem>" pela escadinha (só descontam as reservas do mesmo degrau ou ' \
                                                    'de cima). sale = atacado, stock_transfer = abastecimento, b2c_transfer = B2B→B2C, b2c_orders = site, b2c_to_b2b. Vazio = não.' },
                        skus: { type: 'array', items: { type: 'string' }, description: 'SKUs exatos (ex.: TAI-1435-P). Vazio = usar o filtro ou todo o cadastro.' },
                        filtro: { type: 'string', description: 'Trecho do SKU ou do nome do produto (ex.: TAI-1435, "legging"). Vazio = sem filtro.' },
                        so_com_saldo: { type: 'boolean', description: 'true: só os SKUs com algo no Correios ou reservado no Honey (padrão para listas grandes).' }
                      } } },
      { name: 'estoque_lojas',
        description: 'Saldo disponível nas lojas físicas (locations da Shopify), consultado na hora. Sem SKU nem filtro só dá para uma loja por ' \
                     'vez (o cadastro inteiro); com SKU ou filtro, todas as lojas lado a lado. Devolve totais, prévia e o conjunto.',
        parameters: { type: 'object', additionalProperties: false, required: %w[loja skus filtro so_com_saldo],
                      properties: {
                        loja: { type: 'string', description: 'Nome ou slug da loja (ex.: "BH Shopping", "lagoa_seca"). Vazio = todas.' },
                        skus: { type: 'array', items: { type: 'string' }, description: 'SKUs exatos. Vazio = usar o filtro.' },
                        filtro: { type: 'string', description: 'Trecho do SKU ou do nome do produto. Vazio = sem filtro.' },
                        so_com_saldo: { type: 'boolean', description: 'true: só linhas com saldo diferente de zero.' }
                      } } },
      { name: 'historico_sku',
        description: 'Linha do tempo de um SKU (ou de um modelo, ex.: TAI-1435 pega todos os tamanhos) em todo o Honey: notas de entrada e ' \
                     'colocação no Log02/Log03, pedidos de atacado/abastecimento/transferência, reservas atuais, vendas do site e do PDV, ' \
                     'retiradas, correções/inventário e transferências entre lojas, com totais por tipo. Devolve o conjunto para gerar_arquivo.',
        parameters: { type: 'object', additionalProperties: false, required: %w[sku desde],
                      properties: {
                        sku: { type: 'string', description: 'SKU exato (TAI-1435-P) ou o começo do SKU do modelo (TAI-1435).' },
                        desde: { type: 'string', description: 'Data inicial AAAA-MM-DD. Vazio = últimos 180 dias.' }
                      } } },
      { name: 'pontos_de_atencao',
        description: 'Painel do que precisa de atenção em estoque agora, tudo do banco (rápido, sem varrer o Correios): notas de entrada ' \
                     'sem colocação ou com divergência, reservas antigas (pedidos parados sem ir ao Correios), pedidos do Log02 por etapa ' \
                     'e há quanto tempo, correções pendentes nas lojas, transferências aguardando aprovação ou paradas, falhas da última ' \
                     'sincronização com o site e importação de vendas. Use em "resumo geral", "o que está preocupante", "o que fazer hoje".',
        parameters: { type: 'object', additionalProperties: false, required: [], properties: {} } },
      { name: 'notas_de_entrada',
        description: 'Notas fiscais de entrada (compras) com a situação da Colocação de estoque calculada como o Honey faz: aguardando, em ' \
                     'colocação ou colocada (as duas notas de remessa autorizadas), as peças da nota e de cada lado (Log02/Log03), a ' \
                     'conferência SKU a SKU (divergências) e as notas de remessa. Use sempre para perguntas sobre entrada/colocação.',
        parameters: { type: 'object', additionalProperties: false, required: %w[numero limite],
                      properties: { numero: { type: 'string', description: 'Número da nota. Vazio = as mais recentes.' },
                                    limite: { type: 'integer', description: 'Quantas notas (mais recentes primeiro), até 30.' } } } },
      { name: 'pedidos_log02',
        description: 'Pedidos do Honey que saem do Log02 (atacado, abastecimento das lojas e transferências B2B↔B2C) com os valores e situações ' \
                     'calculados pelo próprio Honey: total (itens com desconto por peça, menos o desconto do pedido; sem frete), peças, ' \
                     'situação, etapa no Log02, NF-e autorizadas, Correios e rastreio. Totais, por situação, por tipo e ranking de clientes. ' \
                     'Use SEMPRE para vendas/faturamento do atacado e abastecimentos, em vez de somar no SQL.',
        parameters: { type: 'object', additionalProperties: false, required: %w[tipo de ate incluir_cancelados cliente],
                      properties: {
                        tipo: { type: 'string', enum: ['', 'sale', 'stock_transfer', 'b2c_transfer'], description: 'sale = atacado; stock_transfer = abastecimento; b2c_transfer = transferências B2B↔B2C; vazio = todos.' },
                        de: { type: 'string', description: 'Data inicial AAAA-MM-DD (data do pedido, horário de Brasília). Vazio = 30 dias atrás.' },
                        ate: { type: 'string', description: 'Data final AAAA-MM-DD, inclusive. Vazio = hoje.' },
                        incluir_cancelados: { type: 'boolean', description: 'false (padrão): cancelados ficam fora dos totais.' },
                        cliente: { type: 'string', description: 'Trecho do nome/CNPJ do cliente ou destino. Vazio = todos.' }
                      } } },
      { name: 'conferir_pedido_log02',
        description: 'Um pedido do Honey (atacado/abastecimento/transferência) por número: situação, etapa no Log02, itens e se o estoque atende ' \
                     'cada item, com a MESMA conta que o Honey faz ao salvar o pedido (Correios − reservas que a escadinha manda respeitar, ' \
                     'sem contar o próprio pedido), mais notas, tentativas no Correios e rastreio.',
        parameters: { type: 'object', additionalProperties: false, required: %w[numero],
                      properties: { numero: { type: 'string', description: 'Número do pedido no Honey (ex.: 157).' } } } },
      { name: 'transferencias_lojas',
        description: 'Transferências entre lojas com a situação geral calculada pelo Honey (aguardando aprovação, aberta, em andamento, ' \
                     'concluída, cancelada, reprovada), as remessas por loja de origem com a situação de cada uma, destino, quem pediu e peças.',
        parameters: { type: 'object', additionalProperties: false, required: %w[situacao desde],
                      properties: {
                        situacao: { type: 'array', items: { type: 'string', enum: InternalTransfer::STATUS_LABELS.keys }, description: 'Filtrar por situação geral. Vazio = todas.' },
                        desde: { type: 'string', description: 'Criadas a partir de AAAA-MM-DD. Vazio = últimos 90 dias.' }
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
        description: 'Consulta livre (um SELECT do MySQL 8) em qualquer tabela do Honey (as de estoque estão descritas no prompt; para as ' \
                     'outras, chame descrever_tabelas antes). Só leitura; até 20 mil linhas e 20 segundos; senhas e tokens não saem ' \
                     '(liste as colunas em vez de usar *). Devolve as colunas, uma prévia e o id do conjunto para gerar_arquivo.',
        parameters: { type: 'object', additionalProperties: false, required: %w[sql titulo],
                      properties: {
                        sql: { type: 'string', description: 'Um único SELECT (ou WITH … SELECT). Dê nomes claros em português às colunas (AS `Quantidade`).' },
                        titulo: { type: 'string', description: 'Título curto do que a consulta traz (vira o nome da planilha).' }
                      } } },
      { name: 'descrever_tabelas',
        description: 'Colunas (com tipo), enums (valor gravado = nome), ligações (belongs_to) e a explicação de tabelas do Honey, para montar a consulta certa.',
        parameters: { type: 'object', additionalProperties: false, required: %w[tabelas],
                      properties: { tabelas: { type: 'array', items: { type: 'string' }, description: 'Nomes das tabelas (ex.: ["tickets", "hr_employees"]).' } } } },
      { name: 'manual_do_honey',
        description: 'Busca no manual do Honey: as telas (caminho, para que servem, quando usar, ações, situações e termos) e as regras de negócio. ' \
                     'Use quando perguntarem como fazer algo, onde fica, o que significa uma situação ou como funciona um fluxo.',
        parameters: { type: 'object', additionalProperties: false, required: %w[busca],
                      properties: { busca: { type: 'string', description: 'Palavras do assunto (ex.: "retirada de estoque reverter", "nota rejeitada").' } } } },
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
        labels = model ? labels_of(model) : []
        "- #{table}: #{about}\n  colunas: #{cols}#{"\n  enums (valor gravado=nome): #{enums.join('; ')}" if enums.any?}" \
          "#{"\n  rótulos para mostrar: #{labels.join('; ')}" if labels.any?}"
      end.join("\n")
    rescue StandardError => e
      "(não consegui ler o esquema: #{e.message})"
    end

    # Rótulos que o sistema mostra (constantes do modelo como STATUS_LABELS, REASONS, STATUSES, SOURCES): "código=Rótulo".
    def self.labels_of(model)
      model.constants(false).filter_map do |name|
        value = model.const_get(name)
        next unless value.is_a?(Hash) && value.any? && value.keys.all? { |k| k.is_a?(String) || k.is_a?(Symbol) }

        pairs = value.filter_map do |k, v|
          label = v.is_a?(String) ? v : (v.is_a?(Array) && v.first.is_a?(String) ? v.first : (v.is_a?(Hash) && v[:label]))
          "#{k}=#{label}" if label && !label.match?(/\A[A-Z0-9_]+\z/) # nome de variável de ambiente não é rótulo
        end
        "#{name} #{pairs.join(', ')}" if pairs.size == value.size && pairs.size <= 20
      end
    rescue StandardError
      []
    end

    attr_reader :files

    def initialize(user)
      @user = user
      @datasets = {} # os conjuntos desta resposta (o cache guarda para as próximas)
      @files = [] # { io:, filename:, content_type: }, anexados à resposta (Ai::StockChat#attach_files)
    end

    def call(name, args)
      @current = [name, args]
      result = case name
               when 'estoque_correios' then correios_stock(args)
               when 'reservas_pendentes' then reservations(args)
               when 'estoque_lojas' then store_stock(args)
               when 'notas_de_entrada' then stock_entries(args)
               when 'pontos_de_atencao' then attention
               when 'pedidos_log02' then log02_orders(args)
               when 'conferir_pedido_log02' then check_log02_order(args)
               when 'transferencias_lojas' then store_transfers(args)
               when 'historico_sku' then sku_history(args)
               when 'consultar_banco' then query(args)
               when 'descrever_tabelas' then describe_tables(args)
               when 'manual_do_honey' then HoneyManual.search(args['busca'])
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
      origin = StockReservationPriority::SOURCES.key?(args['para_origem'].to_s) ? args['para_origem'].to_s : nil
      account = StockReservationPriority.account_of(origin) if origin # a origem diz o estoque

      products = product_scope(skus, filter)
      list = skus.presence || products.pluck(:sku).map { |s| s.to_s.strip.upcase }.compact_blank.uniq
      return { erro: 'Nenhum SKU encontrado com esse filtro no cadastro do Honey.' } if list.empty?

      full = skus.empty? && filter.empty?
      stocks, taken_at = full ? full_snapshot(account, list) : [fetch_stocks(list, account), Time.current]
      names = Product.where(sku: list).pluck(:sku, :shopify_product_name, :option1, :option2).to_h { |s, *rest| [s.to_s.upcase, rest] }
      reserved = StockReservation.where(account:, sku: list).group(:sku).sum(:quantity).transform_keys(&:upcase).transform_values { |q| q.ceil }
      # Escadinha: para a origem pedida só contam as reservas do mesmo degrau ou de cima (B2bStockAvailability).
      for_origin = origin && reserved_by(account, list, StockReservationPriority.counted_sources(origin))
      # O que a sincronização manda para a Shopify (site): Log03 − reservas acima ou no degrau dos pedidos do site, nunca negativo.
      for_site = account == 'b2c' && reserved_by('b2c', list, StockReservationPriority.ahead_of('b2c_orders'), only_listed: true)
      extra_columns = [(origin && "Disponível para #{StockReservationPriority::SOURCES.dig(origin, :label)} (escadinha)"),
                       (for_site ? 'Vai para o site (Shopify)' : nil)].compact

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
        row = [sku, name, opt1, opt2, s[:total], s[:reservado], s[:disponivel], honey, s[:disponivel] - honey]
        row << (s[:disponivel] - for_origin[sku].to_i) if for_origin
        row << [s[:disponivel] - for_site[sku].to_i, 0].max if for_site
        row
      end.sort_by { |r| [-r[8], r[0]] }
      columns = STOCK_COLUMNS + extra_columns

      dataset = store_dataset("Estoque #{ACCOUNTS[account]}", columns, rows)
      { conjunto: dataset, estoque: ACCOUNTS[account], consultado_em: time(taken_at), skus_consultados: list.size, linhas: rows.size,
        totais: { total_no_correios: rows.sum { |r| r[4] }, reservado_no_correios: rows.sum { |r| r[5] }, disponivel_no_correios: rows.sum { |r| r[6] },
                  reservado_no_honey: rows.sum { |r| r[7] }, disponivel_real: rows.sum { |r| r[8] },
                  skus_com_disponivel_real_negativo: rows.count { |r| r[8].negative? },
                  **extra_columns.each_with_index.to_h { |c, i| [c, rows.sum { |r| r[9 + i] }] } },
        sem_resposta_do_correios: failed.size.positive? ? { total: failed.size, exemplos: failed.first(20) } : nil,
        colunas: columns, previa: rows.first(PREVIEW) }.compact
    end

    # SKU => peças reservadas pelas origens dadas (reserva sem origem sempre conta, como em StockReservation.reserved_for).
    def reserved_by(account, skus, sources, only_listed: false)
      scope = StockReservation.where(account:, sku: skus)
      scope = only_listed ? scope.where(source: sources) : scope.where(source: sources).or(scope.where(source: nil))
      scope.group(:sku).sum(:quantity).transform_keys(&:upcase).transform_values(&:ceil)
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

    # ---- lojas (Shopify) ----

    def store_stock(args)
      locations = Location.where.not(shopify_location_id: [nil, '']).order(:name).to_a
      wanted = I18n.transliterate(args['loja'].to_s.strip.downcase)
      if wanted.present?
        locations = locations.select { |l| [l.name, l.slug].any? { |v| I18n.transliterate(v.to_s.downcase).include?(wanted) } }
        return { erro: "Não achei a loja \"#{args['loja']}\". Lojas: #{Location.where.not(shopify_location_id: [nil, '']).pluck(:name).join(', ')}." } if locations.empty?
      end
      skus = Array(args['skus']).map { |s| s.to_s.strip.upcase }.compact_blank.uniq
      filter = args['filtro'].to_s.strip
      return { erro: 'Sem SKU nem filtro, escolha uma loja (o cadastro inteiro de todas as lojas é grande demais de uma vez).' } if skus.empty? && filter.empty? && locations.size > 1

      products = product_scope(skus, filter).where.not(shopify_inventory_item_id: [nil, '']).pluck(:sku, :shopify_product_name, :option1, :shopify_inventory_item_id)
      return { erro: 'Nenhum produto com cadastro na Shopify para esse SKU/filtro.' } if products.empty?

      ids = products.map(&:last)
      inventory = ShopifyInventoryService.new
      levels = locations.to_h { |l| [l.name, inventory.available_quantities(l.shopify_location_id, ids)] }
      rows = products.filter_map do |sku, name, size, item_id|
        values = locations.map { |l| levels[l.name][item_id.to_s.split('/').last] }
        next if args['so_com_saldo'] && values.all? { |v| v.to_i.zero? }

        [sku.to_s.upcase, name, size, *values, values.sum(&:to_i)]
      end.sort_by { |r| [-r.last, r[0]] }
      columns = ['SKU', 'Produto', 'Tamanho', *locations.map(&:name), 'Total']
      dataset = store_dataset("Estoque das lojas#{" - #{locations.first.name}" if locations.size == 1}", columns, rows)
      { conjunto: dataset, consultado_em: time(Time.current), lojas: locations.map(&:name), linhas: rows.size,
        totais_por_loja: locations.each_with_index.to_h { |l, i| [l.name, rows.sum { |r| r[3 + i].to_i }] },
        observacao: 'Disponível na Shopify (vazio = o produto não está estocado naquela loja).', colunas: columns, previa: rows.first(PREVIEW) }
    end

    # ---- histórico de um SKU ----

    HISTORY_COLUMNS = ['Data', 'Movimento', 'Documento', 'Onde / quem', 'SKU', 'Quantidade', 'Situação'].freeze

    def sku_history(args)
      ref = args['sku'].to_s.strip.upcase
      return { erro: 'Informe o SKU.' } if ref.size < 3

      since = (Date.parse(args['desde'].to_s) rescue nil) || 180.days.ago.to_date
      products = Product.where(sku: ref).to_a
      products = Product.where('sku LIKE ?', "#{Product.sanitize_sql_like(ref)}%").limit(60).to_a if products.empty?
      skus = (products.map { |p| p.sku.to_s.upcase } + [ref]).uniq
      by_id = products.index_by(&:id)
      ids = products.map(&:id)
      rows = []
      add = ->(at, kind, doc, where, sku, qty, status) { rows << [at, kind, doc, where, sku, qty, status] if at.nil? || at.to_date >= since }

      StockEntryItem.joins(:stock_entry).where(sku: skus).includes(:stock_entry).find_each do |i|
        e = i.stock_entry
        add.call(e.issued_at, 'Entrada (nota de compra)', "NF #{e.number}", e.supplier_name, i.sku, i.quantity.to_i, StockEntry::STATUSES.dig(e.status, 0))
      end
      StockPlacement.includes(:stock_entry).where('created_at >= ?', since.beginning_of_day).find_each do |pl|
        pl.quantities.each do |sku, qty|
          next unless skus.include?(sku.to_s.upcase)

          add.call(pl.created_at, "Colocação no #{pl.side.capitalize}", "NF entrada #{pl.stock_entry&.number}", pl.label, sku, qty,
                   pl.authorized_note ? 'Remessa autorizada' : 'Remessa ainda não autorizada')
        end
      end
      B2bOrderItem.joins(:b2b_order).where(sku: skus).where('b2b_orders.created_at >= ?', since.beginning_of_day).includes(b2b_order: %i[client transfer_location]).find_each do |i|
        o = i.b2b_order
        kind = { 'sale' => 'Saída Log02: atacado', 'stock_transfer' => 'Saída Log02: abastecimento', 'b2c_transfer' => o.b2c_to_b2b? ? 'Transferência B2C → B2B' : 'Transferência B2B → B2C' }[o.kind]
        status = [o.status.humanize, o.correios_order_id ? "no Correios #{o.correios_order_id}" : 'ainda não criado no Correios'].join(' · ')
        add.call(o.created_at, kind, "Pedido Honey ##{o.id}", HoneyB2bLog.destination_name(o), i.sku, -i.quantity.to_i, status)
      end
      # Reservas não entram na linha do tempo (o pedido de atacado já aparece como saída): vão num resumo à parte.
      reservations = StockReservation.where(sku: skus).map do |r|
        { estoque: r.account == 'b2b' ? 'Log02' : 'Log03', pedido: r.tiny_order_id, origem: StockReservationPriority::SOURCES.dig(r.source, :label),
          destino: r.customer_name, sku: r.sku, pecas: r.quantity.to_i }
      end
      OrderItem.joins(:order).where(product_id: ids).where('orders.shopify_creation_date >= ?', since.beginning_of_day).includes(order: :location).find_each do |i|
        o = i.order
        add.call(o.shopify_creation_date, 'Venda (Shopify)', ["Shopify #{o.shopify_order_id}", o.tiny_order_id && "Tiny #{o.tiny_order_id}"].compact.join(' / '), o.location&.name || 'Site', by_id[i.product_id]&.sku || i.sku, -i.quantity.to_i,
                 i.canceled ? 'Item cancelado' : nil)
      end
      OrderPdvItem.joins(:order_pdv).where(product_id: ids).where('order_pdvs.created_at >= ?', since.beginning_of_day).includes(:order_pdv).find_each do |i|
        o = i.order_pdv
        add.call(o.created_at, 'Venda no PDV', "PDV ##{o.id}", o.store_type, i.sku, -i.quantity.to_i, o.status)
      end
      StockWithdrawalItem.where(product_id: ids).includes(:stock_withdrawal, :location).find_each do |i|
        w = i.stock_withdrawal
        add.call(i.withdrawn_at || w.withdrawal_date&.in_time_zone, "Retirada (#{StockWithdrawal::REASONS[w.reason] || w.reason})", "Retirada ##{w.id}", i.location&.name,
                 by_id[i.product_id]&.sku, -i.quantity.to_i, i.status)
      end
      # Controle de estoque: só as linhas com diferença entram na linha do tempo; as conferidas sem diferença viram um total.
      stores = Location.pluck(:slug, :name).to_h
      checked_ok = 0
      StockCorrectionItem.where(product_id: ids).joins(:stock_correction).includes(:stock_correction).find_each do |i|
        c = i.stock_correction
        at = i.executed_at || c.correction_date&.in_time_zone
        next if c.deleted_at || (at && at.to_date < since)

        unless i.needs_correction || i.executed
          checked_ok += 1 if i.checked
          next
        end
        diff = i.corrected_stock && i.stock_before ? i.corrected_stock - i.stock_before : nil
        add.call(at, i.executed ? 'Correção de estoque (loja)' : 'Correção pendente (loja)', "Controle ##{c.id}", stores[c.location] || c.location, by_id[i.product_id]&.sku, diff,
                 i.executed ? "de #{i.stock_before} para #{i.corrected_stock}" : "contado #{i.corrected_stock.inspect}, sistema #{i.current_stock.inspect} · ainda não executada")
      end
      InternalTransferItem.where(product_id: ids).includes(internal_transfer_shipment: [:origin_location, { internal_transfer: :destination_location }]).find_each do |i|
        sh = i.internal_transfer_shipment
        add.call(sh.created_at, 'Transferência entre lojas', "Transferência ##{sh.internal_transfer_id}",
                 "#{sh.origin_location&.name} → #{sh.internal_transfer&.destination_location&.name}", by_id[i.product_id]&.sku, i.quantity.to_i, "#{sh.status} / item #{i.status}")
      end

      rows.sort_by! { |r| r[0] || Time.zone.at(0) }.reverse!
      rows.map! { |r| [r[0] && I18n.l(r[0].in_time_zone, format: '%d/%m/%Y %H:%M'), *r[1..]] }
      dataset = store_dataset("Histórico #{ref}", HISTORY_COLUMNS, rows)
      { conjunto: dataset, sku: ref, skus: skus.first(60), desde: I18n.l(since), cadastro: products.first(5).map { |p| { sku: p.sku, nome: p.shopify_product_name, tamanho: p.option1, preco: p.price, custo: p.cost, ncm: p.ncm }.compact },
        movimentos: rows.size, conferencias_sem_diferenca_nas_lojas: checked_ok, reservas_atuais_pedidos_nao_criados_no_correios: reservations,
        totais_por_movimento: rows.group_by { |r| r[1] }.transform_values { |l| { registros: l.size, pecas: l.sum { |r| r[5].to_i } } },
        observacao: 'Quantidade positiva entra, negativa sai. Venda da Shopify inclui o site e as lojas (Onde). Saldo atual: use estoque_correios / estoque_lojas.',
        colunas: HISTORY_COLUMNS, previa: rows.first(PREVIEW) }
    end

    # ---- pontos de atenção ----

    def attention
      days = ->(t) { t && ((Time.current - t) / 1.day).floor }
      entries = StockEntry.includes(:items, placements: :fiscal_notes).recent.limit(30).to_a.reject { |e| e.status == 'colocada' }
      old_reservations = StockReservation.where('order_date < ?', 3.days.ago.to_date).group(:account, :tiny_order_id, :customer_name, :order_date).sum(:quantity)
      log02 = B2bOrder.honey_flow.where.not(status: :cancelado).where('created_at > ?', 60.days.ago).includes(:b2b_order_items).to_a
                      .reject { |o| %w[shipped carrier completed canceled notes_only].include?(o.log_stage) }
      transfers = InternalTransfer.where('created_at > ?', 120.days.ago).includes(:destination_location, shipments: :origin_location).to_a
      open_transfers = transfers.select { |t| %w[aguardando_aprovacao aberto em_andamento].include?(t.overall_status) }
      corrections = StockCorrection.where(status: 'pending', deleted_at: nil).order(:correction_date).to_a
      stores = Location.pluck(:slug, :name).to_h
      sync = Attempt.where(kinds: :sync_correios_stock).order(id: :desc).first
      {
        notas_de_entrada_nao_colocadas: entries.map do |e|
          { numero: e.number, fornecedor: e.supplier_name, importada_ha_dias: days.call(e.created_at), situacao: StockEntry::STATUSES.dig(e.status, 0),
            lados_com_csv: e.placements.map(&:side), remessas_autorizadas: e.placements.count(&:authorized_note), skus_divergentes: e.reconciliation.count { |r| !r[:diff].zero? || r[:outside] } }
        end,
        reservas_com_mais_de_3_dias: old_reservations.map { |(acc, order, name, date), q| { estoque: acc == 'b2b' ? 'Log02' : 'Log03', pedido: order, destino: name, desde: date && I18n.l(date), dias: date && (Date.current - date).to_i, pecas: q.to_i } }
                                                     .sort_by { |r| -r[:dias].to_i },
        pedidos_log02_em_andamento: log02.group_by(&:log_stage).to_h do |stage, list|
          [B2bOrder::LOG_STAGES.dig(stage, 0), list.sort_by(&:created_at).map { |o| { pedido: o.id, destino: HoneyB2bLog.destination_name(o).to_s.strip, dias_desde_o_pedido: days.call(o.created_at), pecas: o.b2b_order_items.sum { |i| i.quantity.to_i } } }]
        end,
        correcoes_pendentes_nas_lojas: { total: corrections.size, por_loja: corrections.group_by { |c| stores[c.location] || c.location }.transform_values(&:size),
                                         mais_antigas: corrections.first(5).map { |c| { controle: c.id, loja: stores[c.location] || c.location, data: c.correction_date && I18n.l(c.correction_date), motivo: c.reason.to_s.strip } } },
        transferencias_entre_lojas_abertas: open_transfers.group_by(&:overall_status_label).transform_values do |list|
          list.map { |t| { transferencia: t.id, destino: t.destination_location&.name, dias: days.call(t.created_at), origens: t.shipments.map { |sh| "#{sh.origin_location&.name}: #{sh.status_label}" }.join('; ') } }
        end,
        sincronizacao_com_o_site: sync && { quando: time(sync.created_at), mensagem: sync.message.to_s.truncate(160), falhas: StockSyncFailure.where(attempt_id: sync.id).group(:stage).count,
                                            tela_com_os_skus: "/stock_syncs/#{sync.id}" },
        observacao: 'Disponível real negativo não entra aqui (exige varrer o Correios): use estoque_correios se a pessoa quiser.'
      }.compact
    end

    # ---- notas de entrada e colocação ----

    def stock_entries(args)
      scope = StockEntry.includes(:items, placements: :fiscal_notes).recent
      scope = scope.where(number: args['numero'].to_s.gsub(/\D/, '')) if args['numero'].present?
      list = scope.limit(args['limite'].to_i.clamp(1, 30)).to_a
      return { erro: 'Nenhuma nota de entrada encontrada.' } if list.empty?

      { notas: list.map do |e|
        rec = e.reconciliation
        divergent = rec.reject { |r| r[:diff].zero? && !r[:outside] }
        { numero: e.number, serie: e.series, fornecedor: e.supplier_name, emitida: e.issued_at && I18n.l(e.issued_at.to_date), importada: time(e.created_at),
          valor: e.total_value.to_f, pecas_na_nota: e.pieces, skus: e.quantities.size,
          situacao: StockEntry::STATUSES.dig(e.status, 0), explicacao: StockEntry::STATUSES.dig(e.status, 2),
          lados: StockPlacement::SIDES.keys.to_h do |side|
            pl = e.placement(side)
            [side, pl ? { csv_enviado: time(pl.created_at), pecas: pl.pieces, ciente_da_divergencia: pl.divergence_acknowledged_at && time(pl.divergence_acknowledged_at),
                          notas_de_remessa: pl.notes_by_recent.map { |n| { numero: n.number, situacao: n.status, ambiente: n.environment, autorizada_em: n.authorized_at && time(n.authorized_at) }.compact } }.compact
                       : 'CSV ainda não enviado']
          end,
          conferencia: { bate: e.balanced?, skus_divergentes: divergent.size,
                         exemplos: divergent.first(15).map { |r| { sku: r[:sku], nota: r[:entry], log02: r[:log02], log03: r[:log03], diferenca: r[:diff], fora_da_nota: r[:outside] || nil }.compact } } }
      end }
    end

    # ---- pedidos do Log02 (Honey) ----

    LOG02_COLUMNS = ['Pedido', 'Tipo', 'Data', 'Cliente / destino', 'CNPJ/CPF', 'Consultor', 'Situação', 'Etapa no Log02', 'Peças', 'Total dos itens',
                     'Desconto do pedido', 'Total', 'Frete', 'NF-e autorizadas', 'Pedido no Correios', 'Rastreio'].freeze

    def log02_orders(args)
      from = (Date.parse(args['de'].to_s) rescue nil) || 30.days.ago.to_date
      to = (Date.parse(args['ate'].to_s) rescue nil) || Date.current
      scope = B2bOrder.where(created_at: from.in_time_zone.beginning_of_day..to.in_time_zone.end_of_day)
                      .includes(:b2b_order_items, :client, :transfer_location, :consultant, :fiscal_notes).order(:created_at)
      scope = scope.where(kind: args['tipo']) if B2bOrder.kinds.key?(args['tipo'].to_s)
      list = scope.to_a
      if args['cliente'].present?
        term = I18n.transliterate(args['cliente'].to_s.downcase)
        list.select! { |o| I18n.transliterate([HoneyB2bLog.destination_name(o), o.client&.registration].join(' ').downcase).include?(term) }
      end
      canceled, valid = list.partition(&:cancelado?)
      shown = args['incluir_cancelados'] ? list : valid
      kind = ->(o) { o.sale? ? 'Atacado' : (o.stock_transfer? ? 'Abastecimento' : "Transferência #{B2bOrder::DIRECTION_LABELS[o.transfer_direction]}") }
      rows = shown.map do |o|
        notes = o.fiscal_notes.select { |n| n.producao? && n.autorizada? }.map(&:number)
        [o.id, kind.call(o), I18n.l(o.created_at.to_date), HoneyB2bLog.destination_name(o), o.client&.registration, o.consultant&.name || o.salesperson_name,
         B2bOrder::STATUS_LABELS[o.status] || o.status, B2bOrder::LOG_STAGES.dig(o.log_stage, 0), o.b2b_order_items.sum { |i| i.quantity.to_i },
         o.items_total.to_f.round(2), o.discount_amount.to_f.round(2), o.total.to_f.round(2), o.freight_value&.to_f, notes.join(', ').presence, o.correios_order_id, o.tracking_code.presence]
      end
      sales = rows.select { |r| r[1] == 'Atacado' }
      dataset = store_dataset("Pedidos Log02 #{I18n.l(from)} a #{I18n.l(to)}", LOG02_COLUMNS, rows)
      { conjunto: dataset, periodo: "#{I18n.l(from)} a #{I18n.l(to)} (data do pedido)", pedidos: rows.size, cancelados_fora_dos_totais: args['incluir_cancelados'] ? nil : canceled.size,
        pecas: rows.sum { |r| r[8] }, total: rows.sum { |r| r[11] }.round(2),
        por_tipo: rows.group_by { |r| r[1] }.transform_values { |l| { pedidos: l.size, pecas: l.sum { |r| r[8] }, total: l.sum { |r| r[11] }.round(2) } },
        por_situacao: rows.group_by { |r| r[6] }.transform_values(&:size),
        por_etapa_no_log02: rows.group_by { |r| r[7] }.transform_values(&:size),
        por_destino: rows.group_by { |r| [r[1], r[3].to_s.strip] }.map { |(k, name), l| { tipo: k, destino: name, pedidos: l.size, pecas: l.sum { |r| r[8] }, total: l.sum { |r| r[11] }.round(2) } }
                         .sort_by { |c| -c[:pecas] }.first(40),
        por_consultor: sales.group_by { |r| r[5].presence || '(sem consultor)' }.map { |name, l| { consultor: name, pedidos: l.size, pecas: l.sum { |r| r[8] }, total: l.sum { |r| r[11] }.round(2) } }
                            .sort_by { |c| -c[:total] },
        clientes_do_atacado_por_total: sales.group_by { |r| [r[3], r[4]] }.map { |(name, doc), l| { cliente: name, documento: doc, pedidos: l.size, pecas: l.sum { |r| r[8] }, total: l.sum { |r| r[11] }.round(2) } }
                                            .sort_by { |c| -c[:total] }.first(15),
        observacao: 'Total = itens (preço − desconto por peça) × quantidade − desconto do pedido; frete à parte. Faturado de verdade = NF-e autorizada.',
        colunas: LOG02_COLUMNS, previa: rows.last(PREVIEW) }.compact
    end

    def check_log02_order(args)
      order = B2bOrder.includes(:b2b_order_items, :fiscal_notes, :client, :transfer_location).find_by(id: args['numero'].to_s.gsub(/\D/, ''))
      return { erro: "Pedido ##{args['numero']} não existe no Honey." } unless order

      source = order.reservation_source
      items = order.b2b_order_items.group_by { |i| i.sku.to_s.strip.upcase }.transform_values { |l| l.sum { |i| i.quantity.to_i } }
      stocks = B2bStockAvailability.correios_stocks(items.keys, account: B2bStockAvailability.account_for(source))
      availability = items.map do |sku, qty|
        r = B2bStockAvailability.build(sku, stocks[sku], exclude_tiny_order_id: order.reservation_key, account: B2bStockAvailability.account_for(source),
                                       sources: B2bStockAvailability.counted_sources(source))
        { sku:, pedido: qty, correios: r.error? ? 'sem resposta do Correios' : r.stock, reservado_por_outros: r.reserved,
          disponivel_para_este_pedido: r.error? ? nil : r.available, atende: r.error? ? nil : r.available >= qty }.compact
      end
      short = availability.select { |a| a[:atende] == false }
      { pedido: order.id, tipo: source, situacao: B2bOrder::STATUS_LABELS[order.status], etapa_no_log02: B2bOrder::LOG_STAGES[order.log_stage]&.join(': '),
        destino: HoneyB2bLog.destination_name(order), criado: time(order.created_at), pedido_no_correios: order.correios_order_id, xml_enviado: time(order.xml_sent_at),
        rastreio: order.tracking_code.presence, total: order.total.to_f.round(2), pecas: items.values.sum,
        notas: order.fiscal_notes.map { |n| { numero: n.number, situacao: n.status, ambiente: n.environment } },
        estoque: { conta_usada: "#{StockReservationPriority::ACCOUNTS[B2bStockAvailability.account_for(source).to_s]} − reservas das origens #{Array(B2bStockAvailability.counted_sources(source)).join(', ')} (sem este pedido)",
                   atende_inteiro: short.empty? && availability.none? { |a| a[:atende].nil? }, itens_que_faltam: short, sem_resposta: availability.count { |a| a[:atende].nil? },
                   itens: availability.first(80) },
        tentativas_no_correios: Attempt.where(b2b_order_id: order.id).order(:id).last(8).map { |a| { quando: time(a.created_at), etapa: a.kinds, situacao: a.status, mensagem: (a.message.presence || a.error).to_s.truncate(200).presence }.compact } }.compact
    end

    # ---- transferências entre lojas ----

    TRANSFER_COLUMNS = ['Transferência', 'Criada em', 'Pedida por', 'Destino', 'Situação', 'Remessas (origem: situação)', 'Peças', 'Observação'].freeze

    def store_transfers(args)
      since = (Date.parse(args['desde'].to_s) rescue nil) || 90.days.ago.to_date
      wanted = Array(args['situacao']).map(&:to_s) & InternalTransfer::STATUS_LABELS.keys
      list = InternalTransfer.where('internal_transfers.created_at >= ?', since.in_time_zone.beginning_of_day)
                             .includes(:destination_location, :requested_by, shipments: %i[origin_location items]).order(created_at: :desc).to_a
      list.select! { |t| wanted.include?(t.overall_status) } if wanted.any?
      rows = list.map do |t|
        [t.id, time(t.created_at), t.requested_by&.name, t.destination_location&.name, t.overall_status_label,
         t.shipments.map { |sh| "#{sh.origin_location&.name}: #{sh.status_label}" }.join('; '), t.shipments.sum { |sh| sh.items.sum { |i| i.quantity.to_i } }, t.notes.to_s.truncate(120)]
      end
      dataset = store_dataset('Transferências entre lojas', TRANSFER_COLUMNS, rows)
      { conjunto: dataset, desde: I18n.l(since), transferencias: rows.size, por_situacao: rows.group_by { |r| r[4] }.transform_values(&:size),
        por_destino_quem_pediu: rows.group_by { |r| r[3] }.transform_values { |l| { transferencias: l.size, pecas: l.sum { |r| r[6] } } }.sort_by { |_, v| -v[:transferencias] }.to_h,
        por_loja_de_origem: list.flat_map(&:shipments).group_by { |sh| sh.origin_location&.name }.transform_values { |l| { remessas: l.size, pecas: l.sum { |sh| sh.items.sum { |i| i.quantity.to_i } } } }
                                .sort_by { |_, v| -v[:remessas] }.to_h,
        colunas: TRANSFER_COLUMNS, previa: rows.first(PREVIEW) }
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
        por_pedido: rows.group_by(&:first).first(60).map { |order, l| { pedido: order, origem: l[0][1], destino: l[0][2], data: l[0][3], skus: l.size, pecas: l.sum { |r| r[7].to_f }.round } },
        colunas: RESERVATION_COLUMNS, previa: rows.first(PREVIEW) }.compact
    end

    # ---- consulta livre ----

    def query(args)
      sql = args['sql'].to_s.strip.sub(/;\s*\z/, '')
      return { erro: 'Mande um SELECT.' } unless sql.match?(/\A\s*(select|with)\b/i)
      return { erro: 'Só um comando por vez, sem ";" no meio.' } if sql.include?(';')
      bare = sql.gsub(/'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*"/, "''") # sem os textos entre aspas
      return { erro: 'Só leitura: tire os comandos de escrita/sistema da consulta.' } if bare.gsub(/`[^`]*`/, '``').match?(BLOCKED_SQL)

      tables = referenced_tables(bare)
      blocked = tables & BLOCKED_TABLES
      return { erro: "Tabela não liberada: #{blocked.join(', ')}." } if blocked.any?

      sensitive = tables.flat_map { |t| self.class.sensitive_columns[t].to_a }.uniq
      named = bare.scan(/\b\w+\b/).map(&:downcase) & sensitive
      return { erro: "Colunas sensíveis não saem: #{named.join(', ')}." } if named.any?
      if sensitive.any? && bare.match?(/(?:select|,)\s*(?:distinct\s+)?(?:`?\w+`?\.)?\*/i)
        return { erro: "Liste as colunas em vez de * (#{tables.select { |t| self.class.sensitive_columns[t].present? }.join(', ')} têm colunas sensíveis)." }
      end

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

    # tabela => colunas sensíveis (senha, token...).
    def self.sensitive_columns
      @sensitive_columns ||= db_tables.to_h { |t| [t, ActiveRecord::Base.connection.columns(t).map(&:name).grep(SENSITIVE_COLUMN).map(&:downcase)] }
    end

    # Para o prompt: as tabelas que não estão em TABLES, cada uma com a explicação do modelo (quando houver).
    def self.other_tables_text
      (db_tables - TABLES.keys - BLOCKED_TABLES).sort.map do |t|
        model = HoneyManual.model_for(t)
        about = model && HoneyManual.model_comment(model)
        "- #{t}#{": #{about.truncate(160)}" if about}"
      end.join("\n")
    end

    def describe_tables(args)
      Array(args['tabelas']).first(8).to_h do |raw|
        t = raw.to_s.strip.downcase
        next [t, { erro: 'tabela não existe' }] unless self.class.db_tables.include?(t)
        next [t, { erro: 'tabela não liberada' }] if BLOCKED_TABLES.include?(t)

        model = HoneyManual.model_for(t)
        sensitive = self.class.sensitive_columns[t]
        cols = ActiveRecord::Base.connection.columns(t).reject { |c| sensitive.include?(c.name.downcase) }.map { |c| "#{c.name} #{c.sql_type}" }
        [t, { explicacao: model && HoneyManual.model_comment(model), colunas: cols,
              enums: model&.defined_enums&.transform_values { |map| map.map { |k, v| "#{v}=#{k}" }.join(' ') }.presence,
              ligacoes: model&.reflect_on_all_associations(:belongs_to)&.map { |a| "#{a.foreign_key} → #{a.klass.table_name rescue a.name}" }.presence,
              colunas_ocultas: sensitive.presence }.compact]
      end
    end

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
      remember(id, title, rows.size)
      id
    end

    # Os últimos conjuntos da pessoa (com a ferramenta e os argumentos que os geraram), para a próxima pergunta
    # ("gera um PDF disso") usar o mesmo conjunto em vez de refazer a consulta de outro jeito.
    def remember(id, title, size)
      key = "ai_stock:recent:#{@user.id}"
      list = (Rails.cache.read(key) || []).last(7)
      Rails.cache.write(key, list + [{ conjunto: id, titulo: title, linhas: size, ferramenta: @current&.first, argumentos: @current&.last, em: time(Time.current) }],
                        expires_in: DATASET_TTL)
    end

    def self.recent_datasets(user) = Rails.cache.read("ai_stock:recent:#{user.id}") || []

    def dataset_key(id) = "ai_stock:dataset:#{@user.id}:#{id}"

    def time(value) = value && I18n.l(value.in_time_zone, format: '%d/%m/%Y %H:%M')
  end
end
