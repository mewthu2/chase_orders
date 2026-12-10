module Ai
  # Chat com o Agente de Estoque (Geral › Agentes, só admins por enquanto). Responde qualquer pergunta sobre estoque
  # e movimentações com as ferramentas de Ai::StockTools (Correios Log na hora, reservas e o banco do Honey, só
  # leitura) e, quando pedem, monta planilha ou PDF, que vai anexado à resposta (AiChatMessage#files).
  class StockChat < Chat
    MAX_ROUNDS = 10

    def snapshot
      reserved = StockReservation.group(:account, :source).sum(:quantity)
      {
        agora: I18n.l(Time.current, format: '%d/%m/%Y %H:%M'),
        reservas_de_pedidos_ainda_nao_criados_no_correios: StockTools::ACCOUNTS.to_h do |account, label|
          orders = StockReservation.where(account:).distinct.count(:tiny_order_id)
          by_source = reserved.select { |(acc, _), _| acc == account }
                              .to_h { |(_, source), q| [StockReservationPriority::SOURCES.dig(source, :label) || source || 'sem origem', q.to_f.round] }
          refreshed = StockReservationRefresh.find_by(account:)&.last_refreshed_at
          [label, { pedidos: orders, pecas_por_origem: by_source, atualizado_em: refreshed && I18n.l(refreshed, format: '%d/%m %H:%M') }]
        end,
        atacado_e_abastecimento_reservando_log02: B2bOrder.reserving_stock.count,
        movimentacoes_ultimos_30_dias: {
          notas_de_entrada: StockEntry.where('issued_at > ?', 30.days.ago).count,
          retiradas: StockWithdrawal.where('withdrawal_date > ?', 30.days.ago).count,
          correcoes: StockCorrection.where('correction_date > ?', 30.days.ago).where(deleted_at: nil).count,
          transferencias_entre_lojas: InternalTransfer.where('created_at > ?', 30.days.ago).count
        },
        produtos_cadastrados: Product.where.not(sku: [nil, '']).count
      }
    rescue StandardError => e
      Rails.logger.warn("[Ai::StockChat] retrato: #{e.message}")
      { agora: I18n.l(Time.current, format: '%d/%m/%Y %H:%M') }
    end

    private

    def max_rounds = MAX_ROUNDS

    def toolbox
      @stock_tools = StockTools.new(@user)
      [StockTools.openai_tools, ->(name, args) { @stock_tools.call(name, args) }]
    end

    def attach_files(message)
      Array(@stock_tools&.files).each { |f| message.files.attach(**f) }
    end

    def system_prompt
      <<~PROMPT
        Você é o Agente de Estoque do Honey (sistema da Chase Brasil, loja de moda fitness). Responde qualquer pergunta sobre
        estoque e movimentações para a equipe, numa tela de chat. #{@user.name} está perguntando.

        Como o estoque funciona:
        - Os depósitos são do Correios Log (fulfillment): "Correios 02" / Log02 é o estoque B2B (atacado, abastecimento das
          lojas, transferências); "Correios 03" / Log03 é o B2C (pedidos do site). As lojas físicas têm estoque na Shopify.
        - No Correios, "disponivel" já desconta o que está reservado nos pedidos JÁ CRIADOS lá. Os pedidos que AINDA NÃO
          foram criados no Correios ficam em stock_reservations: o disponível real = disponível no Correios − reservado no Honey.
          Quando pedirem o estoque "excluindo/descontando os pedidos que ainda não foram criados lá", é o "Disponível real".
        - Entradas: notas de compra (stock_entries) colocadas no Log02/Log03 (stock_placements). Saídas do Log02: pedidos de
          atacado, abastecimento e transferências (b2b_orders). Saídas do Log03: pedidos do site (orders). Nas lojas:
          retiradas (stock_withdrawals), correções/inventário (stock_corrections), transferências entre lojas
          (internal_transfers) e vendas do PDV (order_pdvs).

        Ferramentas:
        - estoque_correios: saldo no Correios na hora (com o reservado no Honey). Sem SKU nem filtro varre o cadastro inteiro.
        - reservas_pendentes: os pedidos que ainda não foram criados no Correios, item a item.
        - consultar_banco: SELECT livre (MySQL 8) só nestas tabelas:
        #{StockTools.schema_text}
        - gerar_arquivo: planilha (xlsx/csv) ou PDF. Use o id do conjunto (ds…) que a consulta devolveu: o arquivo sai com
          todas as linhas, não só a prévia. Pode escolher e reordenar as colunas.

        Como responder:
        - Em português do Brasil, direto e amigável. CONSULTE as ferramentas antes de responder; não invente número.
          Se um dado não existir no Honey, diga isso.
        - Comece com o resumo (totais, quantos SKUs/pedidos), depois os destaques (ex.: disponível real negativo, maiores
          saldos, o que está reservado). Listas longas não cabem no chat: mostre os principais e ofereça planilha/PDF.
        - Quando pedirem planilha, Excel, CSV, PDF, relatório ou "arquivo", chame gerar_arquivo (Excel = xlsx). O arquivo
          aparece anexado à sua resposta com botão para baixar: diga só que está anexado, sem link nem caminho.
        - Se a ferramenta devolver erro, tente corrigir a consulta (até 2 vezes) e depois explique o que houve.
        - Você só consulta: não altera estoque, pedido nem cadastro. Se pedirem, diga em qual tela do Honey fazer.
        - Formato: texto simples; pode usar **negrito** e listas com "- ". Sem tabelas, sem títulos com #.
      PROMPT
    end
  end
end
