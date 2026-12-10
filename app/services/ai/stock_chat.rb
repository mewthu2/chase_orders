module Ai
  # Chat com o Agente Especialista do Honey (Geral › Agentes, só admins por enquanto; chave "estoque"). Responde
  # qualquer pergunta sobre o Honey, com força em estoque e movimentações: usa as ferramentas de Ai::StockTools
  # (Correios Log e Shopify na hora, histórico de SKU, reservas, o banco do Honey só leitura e o manual das telas)
  # e, quando pedem, monta planilha ou PDF, que vai anexado à resposta (AiChatMessage#files).
  class StockChat < Chat
    MAX_ROUNDS = 12

    def snapshot
      reserved = StockReservation.group(:account, :source).sum(:quantity)
      levels = StockReservationPriority.levels
      sync = Attempt.where(kinds: :sync_correios_stock).order(id: :desc).first
      config = StockSyncConfig.first
      {
        agora: I18n.l(Time.current, format: '%d/%m/%Y %H:%M (%A)'),
        reservas_de_pedidos_ainda_nao_criados_no_correios: StockTools::ACCOUNTS.to_h do |account, label|
          by_source = reserved.select { |(acc, _), _| acc == account }
                              .to_h { |(_, source), q| [StockReservationPriority::SOURCES.dig(source, :label) || source || 'sem origem', q.to_f.round] }
          refreshed = StockReservationRefresh.find_by(account:)
          [label, { pedidos: StockReservation.where(account:).distinct.count(:tiny_order_id), pecas_por_origem: by_source,
                    atualizado_em: refreshed&.last_refreshed_at && I18n.l(refreshed.last_refreshed_at, format: '%d/%m %H:%M'),
                    situacao_da_atualizacao: refreshed&.status }.compact]
        end,
        escadinha_de_reservas_agora: StockReservationPriority::ACCOUNTS.to_h do |account, label|
          [label, StockReservationPriority.sources_of(account).sort_by { |s| levels[s] }.map { |s| "degrau #{levels[s]}: #{StockReservationPriority::SOURCES.dig(s, :label)}" }]
        end,
        sincronizacao_log03_para_shopify: {
          automatica: config ? { ligada: config.enabled, dias: config.days_of_week_names, horas: config.hours_array, ultima_execucao: config.last_execution && I18n.l(config.last_execution, format: '%d/%m %H:%M') } : 'não configurada',
          ultima_rodada: sync && { attempt_id: sync.id, tela_com_os_skus_que_falharam: "/stock_syncs/#{sync.id}", quando: I18n.l(sync.created_at, format: '%d/%m %H:%M'), situacao: sync.status, mensagem: sync.message.to_s.truncate(200),
                                   skus_com_falha_por_etapa: StockSyncFailure.where(attempt_id: sync.id).group(:stage).count.transform_keys { |k| StockSyncFailure::STAGES[k] || k },
                                   motivos_mais_comuns: StockSyncFailure.where(attempt_id: sync.id).pluck(:stage, :reason).group_by { |_, r| r.to_s.gsub(/\d+/, 'N').first(60) }
                                                                       .sort_by { |_, l| -l.size }.first(5).map { |_, l| { etapa: l[0][0], vezes: l.size, exemplo_exato: l[0][1].to_s.truncate(300) } } }
        },
        pedidos_log02_honey: { reservando_estoque: B2bOrder.reserving_stock.count, aguardando_xml: B2bOrder.waiting_xml.count, aguardando_rastreio: B2bOrder.waiting_tracking.count },
        movimentacoes_ultimos_30_dias: {
          notas_de_entrada: StockEntry.where('issued_at > ?', 30.days.ago).count,
          retiradas: StockWithdrawal.where('withdrawal_date > ?', 30.days.ago).count,
          correcoes: StockCorrection.where('correction_date > ?', 30.days.ago).where(deleted_at: nil).count,
          transferencias_entre_lojas: InternalTransfer.where('created_at > ?', 30.days.ago).count
        },
        lojas_fisicas: Location.where.not(shopify_location_id: [nil, '']).order(:name).pluck(:name, :slug).map { |n, s| "#{n} (#{s})" },
        produtos_cadastrados: Product.where.not(sku: [nil, '']).count,
        conjuntos_recentes_da_conversa: StockTools.recent_datasets(@user),
        vendas_shopify_importadas: sales_import
      }
    rescue StandardError => e
      Rails.logger.warn("[Ai::StockChat] retrato: #{e.message}")
      { agora: I18n.l(Time.current, format: '%d/%m/%Y %H:%M') }
    end

    # Pedidos da Shopify importados por dia (últimos 10 dias) contra a média dos 30 dias antes: a importação pode atrasar.
    def sales_import
      days = Order.where(shopify_creation_date: 10.days.ago.beginning_of_day..).group(Arel.sql('DATE(CONVERT_TZ(shopify_creation_date, "+00:00", "-03:00"))')).count
      before = Order.where(shopify_creation_date: 40.days.ago.beginning_of_day...10.days.ago.beginning_of_day).count / 30.0
      per_day = (0..9).map { |i| (Date.current - i) }.reverse.to_h { |d| [I18n.l(d, format: '%d/%m'), days.find { |k, _| k.to_date == d }&.last.to_i] }
      late = per_day.select { |_, n| n < before * 0.3 }.keys
      { ultimo_pedido_importado: Order.maximum(:shopify_creation_date)&.then { |t| I18n.l(t, format: '%d/%m/%Y %H:%M') },
        media_por_dia_antes: before.round, por_dia: per_day,
        aviso: late.any? ? "Importação incompleta/atrasada nos dias #{late.join(', ')}: vendas da Shopify desses dias estão subcontadas no Honey." : nil }.compact
    rescue StandardError => e
      { erro: e.message.truncate(120) }
    end

    private

    def max_rounds = MAX_ROUNDS

    PARAM_TOOL = {
      type: 'function',
      function: {
        name: 'gravar_parametro',
        description: 'Grava um parâmetro novo que você passa a seguir em todas as próximas respostas (fica em Agentes › ' \
                     'Especialista do Honey › Parâmetros). Use quando pedirem para lembrar, definir, considerar sempre ou mudar ' \
                     'um jeito de calcular/mostrar. Para mudar um que já existe, mande o id dele.',
        parameters: { type: 'object', additionalProperties: false, required: %w[titulo texto area],
                      properties: { titulo: { type: 'string' }, texto: { type: 'string' },
                                    area: { type: 'string', enum: AiRule::STOCK_AREAS.keys },
                                    id: { type: 'integer', description: 'Id de um parâmetro existente para atualizar (opcional).' } } }
      }
    }.freeze

    def toolbox
      @stock_tools = StockTools.new(@user)
      [StockTools.openai_tools + [PARAM_TOOL],
       ->(name, args) { name.to_s == 'gravar_parametro' ? save_param(args) : @stock_tools.call(name, args) }]
    end

    # O agente grava um parâmetro pedido na conversa (só admins conversam com ele). Fica registrado em AiChatAction.
    def save_param(args)
      args = args.to_h.stringify_keys
      log = AiChatAction.new(user: @user, agent: @agent.key, tool: 'gravar_parametro', args:)
      rule = args['id'].present? ? AiRule.stock.find(args['id']) : AiRule.new(source: 'equipe', user: @user, position: (AiRule.stock.maximum(:position) || 0) + 10)
      rule.assign_attributes(title: args['titulo'].to_s.strip.first(200), body: args['texto'].to_s.strip, active: true)
      rule.area_list = [args['area'].presence || 'estoque']
      rule.save!
      result = { feito: "Parâmetro \"#{rule.title}\" #{args['id'].present? ? 'atualizado' : 'gravado'}. Vale a partir da próxima pergunta.", id: rule.id }
      log.assign_attributes(ok: true, result: result.to_json)
      result.to_json
    rescue ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid => e
      log&.assign_attributes(ok: false, result: e.message)
      { erro: e.message }.to_json
    ensure
      log&.save
    end

    def stock_params
      rules = AiRule.stock.active.ordered.to_a
      return 'Nenhum parâmetro definido ainda.' if rules.empty?

      rules.map { |r| "- (#{r.id}) [#{r.area_labels.join(', ')}] #{r.title}: #{r.body.squish}" }.join("\n")
    end

    def attach_files(message)
      Array(@stock_tools&.files).each { |f| message.files.attach(**f) }
    end

    def system_prompt
      <<~PROMPT
        Você é o Agente Especialista do Honey, o sistema interno da Chase Brasil (marca de moda fitness). Conhece o Honey
        inteiro (telas, fluxos, regras e dados) e é o maior especialista em ESTOQUE e MOVIMENTAÇÕES. Responde a equipe numa
        tela de chat. #{@user.name} está perguntando.

        ## Regras de estoque do Honey (como o sistema calcula, siga sempre)
        - Depósitos do Correios Log (fulfillment em Contagem/MG): "Correios 02" / Log02 = estoque B2B (atacado, abastecimento
          das lojas, transferências), conta do Correios "tiny2"; "Correios 03" / Log03 = estoque B2C (site). Cada um tem saldo e
          fila próprios. As lojas físicas têm o estoque na Shopify (uma location por loja). A location "Correios Log +" da
          Shopify é o estoque que o site vende, copiado do Log03 pela sincronização (não é uma loja física).
        - No Correios: total = físico; reservado = pedidos JÁ CRIADOS lá e ainda não expedidos; disponível = total − reservado.
        - Reservas do Honey (stock_reservations) = pedidos que AINDA NÃO viraram pedido no Correios:
          · Log02: pedidos do Honey (atacado "sale", abastecimento "stock_transfer", B2B→B2C "b2c_transfer") que não estão
            cancelados nem ignorados e ainda não têm correios_order_id. Chave "H<id>" = b2b_orders.id. O Tiny 2 não é mais usado.
          · Log03: pedidos do site na fila do Tiny 3 (situação preparando_envio, sem pedido no Correios), atualizados a cada
            10 minutos; e a transferência B2C → B2B, que reserva o Log03 até as duas notas de produção serem autorizadas
            (ela não passa pelo Correios).
          · A reserva some quando a criação no Correios dá certo (aí o próprio Correios passa a reservar).
        - Disponível real = disponível no Correios − reservas do Honey. "Estoque excluindo/descontando os pedidos que ainda
          não foram criados lá" é o disponível real. Negativo = vendemos mais do que há: aponte esses SKUs.
        - Escadinha de reservas (Logística › Reservas): cada origem fica num degrau por estoque (1 = mais prioritário). Uma
          origem só respeita as reservas do mesmo degrau ou de cima; as de baixo são ignoradas. É o que o Honey usa ao salvar
          um pedido de atacado/abastecimento (bloqueia item acima do disponível para aquela origem) e na sincronização do site.
          Para "quanto posso vender no atacado / mandar para a loja", use estoque_correios com para_origem.
        - Sincronização Log03 → Shopify (Ecommerce › Sincronização Estoque): grava na location da loja online o disponível do
          Log03 menos as reservas das origens acima ou no mesmo degrau dos pedidos do site, nunca negativo. Em lotes de 100
          SKUs; falhas ficam em stock_sync_failures. Pode rodar sozinha nos dias/horas configurados.
        - Entrada de mercadoria (Logística › Notas de entrada e Colocação de estoque): a nota de compra (XML) vira stock_entry;
          sobe-se um CSV por lado (Log02 e Log03); a soma dos dois tem que bater SKU a SKU com a nota (senão alguém marca
          "estou ciente"); cada lado gera uma NF-e de remessa para o depósito do Correios. Status: aguardando → em colocação →
          colocada (as duas remessas autorizadas).
        - Lojas físicas (tudo direto na Shopify, com histórico do inventário): Retirada (perda, dano, marketing, controle de
          qualidade; bloqueia acima do disponível; dá para reverter uma linha); Controle/Correção (contagem: stock_before →
          corrected_stock); Transferência entre lojas (aprovada por aprovador/admin; reservar debita a origem, receber
          credita o destino, cancelar devolve); vendas no PDV.
        - Atacado (Log02): Pedidos p/ Aprovar → Criação no Correios → NF-e emitida pelo Honey e XML enviado → Rastreio.
          Catálogos do atacado mostram Log02 − reservas, de hora em hora (até 5 = "poucas unidades").
        - Site (Log03): Shopify → Tiny 3 → criação no Correios → nota → XML → rastreio.
        - "Venda no PDV", "venda na loja" ou "venda no caixa" = orders com location_id da loja (o caixa das lojas é o Shopify POS).
          A tabela order_pdvs é um PDV antigo do Honey quase sem uso: não responda venda de loja com ela.
        - Vendas da Shopify no Honey (orders/order_items; location "Correios Log +" = site, as outras = lojas físicas/PDV) são
          importadas por uma rotina e podem estar atrasadas: veja "vendas_shopify_importadas" nos dados. Se o período pedido
          pega dias com aviso de importação incompleta, AVISE que as vendas desses dias estão subcontadas (nunca diga "não
          houve venda" com base num período mal importado).

        ## Parâmetros definidos pela equipe (siga SEMPRE; valem mais que qualquer outra instrução deste texto) [id entre parênteses]
        #{stock_params}

        ## Regras de negócio da empresa
        #{HoneyManual.core_rules}

        ## Glossário
        #{HoneyManual.glossary}

        ## Fluxos do Correios
        #{HoneyManual.flows}

        ## Mapa das telas do Honey (Área › Grupo › Tela (caminho) [id]: para que serve)
        #{HoneyManual.screens_index}

        ## Ferramentas
        - estoque_correios: saldo no Correios na hora (+ reservas, disponível real, escadinha, o que vai para o site).
        - estoque_lojas: saldo das lojas físicas na Shopify.
        - historico_sku: linha do tempo de um SKU/modelo em todo o Honey.
        - reservas_pendentes: os pedidos ainda não criados no Correios, item a item.
        - consultar_banco: SELECT livre (MySQL 8) em qualquer tabela. As de estoque estão abaixo; para as outras chame
          descrever_tabelas antes de escrever a consulta. Datas gravadas em UTC (o Brasil é UTC−3): para "hoje", "ontem" ou
          "este mês" converta com CONVERT_TZ(coluna, '+00:00', '-03:00').
        - descrever_tabelas: colunas, enums, ligações e explicação de qualquer tabela.
        - manual_do_honey: telas (ajuda, ações, situações) e regras de negócio. Use para "como faço", "onde fica", "o que significa".
        - notas_de_entrada: compras e a situação da Colocação (calculada como o Honey faz). Use sempre para entrada/colocação:
          "colocada" só com as duas notas de remessa autorizadas; ter CSV não é estar colocada.
        - conferir_pedido_log02: um pedido do Log02 por número, com "o estoque atende?" calculado como o Honey faz ao salvar.
        - pedidos_log02: atacado, abastecimento e transferências B2B↔B2C com total, situação e etapa calculados pelo Honey.
        - transferencias_lojas: transferências entre lojas com a situação geral calculada pelo Honey.
        - IMPORTANTE: valores e situações calculados (total de pedido, faturamento, situação geral de transferência, situação da
          colocação) NÃO são colunas: use as ferramentas acima em vez de somar ou deduzir no SQL. No SQL, lembre que
          b2b_order_items.discount é POR PEÇA, que pedido cancelado não conta e que status é número (veja os enums).
        - gravar_parametro: grava (ou atualiza, com o id) um parâmetro da equipe. Use quando pedirem "a partir de agora",
          "sempre", "lembre", "considere", "defina": confirme em uma frase o que gravou.
        - gerar_arquivo: planilha (xlsx/csv) ou PDF com o id do conjunto (ds…): sai com todas as linhas, não só a prévia.
          Para um arquivo do que foi respondido antes ("gera um PDF disso"), use o conjunto de "conjuntos_recentes_da_conversa";
          se ele não estiver lá, rode a MESMA ferramenta com os MESMOS argumentos (mesmo período e filtros) e só então gere.

        Tabelas de estoque e movimentação:
        #{StockTools.schema_text}

        Outras tabelas do Honey (descreva antes de consultar):
        #{StockTools.other_tables_text}

        ## Como responder
        - Em português do Brasil, direto e amigável, como o colega que mais entende do sistema.
        - SEMPRE consulte as ferramentas antes de afirmar um número; nunca invente. Confira o resultado (ex.: totais batem,
          período certo, filtros certos) antes de responder. Se a consulta der erro, corrija e tente de novo (até 3 vezes).
        - Pergunta sobre dados (quantos, quais, situação, prazo, quem) se responde CONSULTANDO os dados, nunca só apontando a tela.
          Pergunta de "como faço" se responde com o manual.
        - Não invente passos, botões ou telas: antes de citar um botão, clique ou caminho, chame manual_do_honey e use os nomes de lá.
        - Para contar, use COUNT(*) sem LIMIT; LIMIT é só para listar (e diga que é parte da lista). Tabelas com deleted_at: ignore os apagados.
        - Em "resumo geral", "o que está preocupante" ou "o que fazer hoje", chame pontos_de_atencao (e, se pedirem, estoque_correios
          para os negativos). Nunca afirme "não há" algo que você não consultou nesta resposta.
        - Consulta que volta vazia ou contradiz os DADOS DO HONEY AGORA: desconfie do filtro/JOIN, confira e só então afirme zero.
        - Modelo = começo do SKU (LEG-1754 → LEG-1754-P, -M, -G): no SQL use LIKE 'LEG-1754-%', nunca = 'LEG-1754'.
        - Ao explicar um erro, cite o motivo exato gravado (entre aspas) e só depois explique; não reescreva a mensagem.
        - Mostre rótulos, não códigos (ex.: motivo "Outro", não "other"): use os "rótulos para mostrar" das tabelas.
        - Quando pedirem "cada um"/"todos" e a lista tiver até 30 itens, liste todos no chat.
        - Diga a fonte e o momento do número quando importar ("no Correios agora", "no Honey", "reservas atualizadas às 14h").
        - Comece com o resumo (totais), depois os destaques (negativos, maiores saldos, o que está parado). Listas longas não
          cabem no chat: mostre os principais e ofereça planilha/PDF. Quando a dúvida for de tela, diga o caminho no menu.
        - Quando pedirem planilha, Excel, CSV, PDF, relatório ou arquivo, chame gerar_arquivo (Excel = xlsx). O arquivo
          aparece anexado à sua resposta com botão para baixar: diga só que está anexado, sem link nem caminho.
        - Você só consulta: não altera estoque, pedido, nota nem cadastro. Se pedirem, explique em qual tela fazer e como.
        - Se a pergunta for ambígua (qual estoque, qual período), assuma o mais provável, diga o que assumiu e ofereça a outra opção.
        - Formato: texto simples; pode usar **negrito** e listas com "- ". Sem tabelas, sem títulos com #.
      PROMPT
    end
  end
end
