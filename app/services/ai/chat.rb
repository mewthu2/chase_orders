module Ai
  # Chat com o Agente de Completude de Pedidos (ADM › Agentes). A cada pergunta, monta um retrato do que está
  # parado agora (casos do Em ação, filas de integração, atacado do Honey, notas rejeitadas, casos abertos e
  # correções do dia) e a IA responde em português, resumindo, só com esses dados. Só responde: não altera nada.
  #
  #   Ai::Chat.new(user).ask('Quais pedidos estão parados?') # => AiChatMessage da resposta
  class Chat
    HISTORY = 10          # mensagens anteriores que vão junto, para a conversa ter contexto
    MAX_QUESTION = 1_000
    TIMEOUT = 25          # o Heroku corta a requisição em 30s
    MAX_ORDERS = 60       # pedidos listados por erro (o resto vira total)
    SCHEMA = {
      type: 'object', additionalProperties: false, required: %w[resposta],
      properties: { resposta: { type: 'string' } }
    }.freeze

    def initialize(user, agent = Agents::COMPLETUDE)
      @user = user
      @agent = agent
    end

    def messages = @user.ai_chat_messages.where(agent: @agent.key)

    def ask(question)
      question = question.to_s.strip.first(MAX_QUESTION)
      raise ArgumentError, 'Escreva uma pergunta.' if question.blank?

      history = AiChatMessage.for_user(@user, agent: @agent.key, limit: HISTORY)
      messages.create!(role: 'user', content: question)
      answer = begin
        OpenAi.json(system: system_prompt, user: input(question, history), schema: SCHEMA, name: 'agent_chat',
                    timeout: TIMEOUT, temperature: 0.2)['resposta'].to_s.strip
      rescue OpenAi::Failure => e
        "Não consegui responder agora: #{e.message}"
      end
      messages.create!(role: 'assistant', content: answer.presence || 'Não consegui montar uma resposta. Tente de novo.')
    end

    # O que a IA enxerga: o estado do Honey agora (só leitura).
    def snapshot
      radar = Radar.new
      {
        agora: I18n.l(Time.current, format: '%d/%m/%Y %H:%M'),
        agente: agent_state,
        casos_que_o_agente_vigia: radar.cases.map { |c| radar_case(c) },
        filas_de_integracao_ultimos_3_dias: queues,
        atacado_honey_aguardando_xml: B2bOrder.waiting_xml.count,
        notas_rejeitadas_pela_sefaz_ultimos_3_dias: FiscalNote.rejeitada.producao.where('updated_at > ?', 3.days.ago).count,
        casos_abertos_precisam_de_alguem: AiFix.where(status: AiFix::OPEN_STATUSES).order(id: :desc).limit(30).map { |f| fix_row(f) },
        correcoes_de_hoje: today
      }
    end

    private

    def agent_state
      setting = AiAgentSetting.current
      { ligado: setting.enabled && ENV['AI_DOCTOR'] != 'off' && OpenAi.configured?,
        ultima_acao: AiFix.maximum(:created_at)&.then { |t| I18n.l(t, format: '%d/%m %H:%M') } }
    end

    def radar_case(c)
      { area: { 'ncm' => 'NCM do produto', 'endereco' => 'Endereço / CEP', 'nota_fiscal' => 'Nota rejeitada', 'fila' => 'Filas' }[c.area] || c.area,
        pedido: c.title, situacao: Radar::STATES.dig(c.state, 0), detalhe: c.detail.to_s.truncate(300),
        parado_desde: c.since && I18n.l(c.since, format: '%d/%m %H:%M'),
        o_que_o_agente_fez: c.fix&.summary.to_s.truncate(400).presence }.compact
    end

    # Por fila: pedidos cuja última tentativa (nos últimos 3 dias) deu erro, com o número de cada um, agrupados
    # pelo erro; a espera normal dos Correios fica separada.
    def queues
      QueueDoctor::QUEUES.filter_map do |kind, (label, _)|
        recent = Attempt.where(kinds: kind).where('created_at > ?', 3.days.ago)
        last_ids = recent.where("#{QueueDoctor::KEY_SQL} IS NOT NULL").group(Arel.sql(QueueDoctor::KEY_SQL)).maximum(:id).values
        rows = Attempt.where(id: last_ids, status: %w[error fail])
                      .pluck(:tiny_order_id, :b2b_order_id, :order_correios_id, :message, :error, :created_at)
                      .map { |t, b, c, m, e, at| { key: c || t || b, pedido: order_ref(t, b, c), texto: (m.presence || e).to_s, em: at } }
        # Já passou nessa etapa (o sucesso pode estar gravado com outro número do mesmo pedido): não está parado.
        done = QueueDoctor.new.done_keys(kind, rows.map { |r| r[:key] })
        rows.reject! { |r| done.include?(r[:key]) }
        next if rows.empty?

        waiting, others = rows.partition { |r| QueueDoctor.waiting?(r[:texto]) }
        { fila: label, pedidos_com_erro_na_ultima_tentativa: rows.size,
          esperando_os_correios_normal: { total: waiting.size, pedidos: waiting.first(MAX_ORDERS).map { |r| r[:pedido] } },
          com_outros_erros: others.size,
          por_erro: others.group_by { |r| QueueDoctor.normalize(r[:texto]) }.sort_by { |_, list| -list.size }.map do |erro, list|
            { erro:, total: list.size, exemplo_completo: list.first[:texto].truncate(300),
              pedidos: list.sort_by { |r| r[:em] }.first(MAX_ORDERS).map { |r| { pedido: r[:pedido], ultima_tentativa: I18n.l(r[:em], format: '%d/%m %H:%M') } } }
          end }
      end
    rescue StandardError => e
      Rails.logger.warn("[Ai::Chat] filas: #{e.message}")
      []
    end

    def order_ref(tiny_order_id, b2b_order_id, order_correios_id)
      if tiny_order_id then "Tiny #{tiny_order_id}#{" (Correios #{order_correios_id})" if order_correios_id}"
      elsif b2b_order_id then "atacado ##{b2b_order_id}"
      else "Correios #{order_correios_id}"
      end
    end

    def fix_row(fix)
      { quando: I18n.l(fix.created_at, format: '%d/%m %H:%M'), caso: fix.subject, situacao: AiFix::STATUSES.dig(fix.status, 0),
        resumo: fix.summary.to_s.truncate(400) }
    end

    def today
      scope = AiFix.where('created_at > ?', Time.zone.now.beginning_of_day)
      { por_situacao: scope.group(:status).count.transform_keys { |k| AiFix::STATUSES.dig(k, 0) || k },
        ultimas_corrigidas: scope.where(status: 'aplicada').order(id: :desc).limit(10).map { |f| fix_row(f) } }
    end

    def input(question, history)
      convo = history.map { |m| "#{m.assistant? ? 'AGENTE' : 'EQUIPE'}: #{m.content.truncate(1_500)}" }.join("\n\n")
      [("CONVERSA ATÉ AQUI:\n#{convo}" if convo.present?),
       "DADOS DO HONEY AGORA (JSON):\n#{JSON.pretty_generate(snapshot)}",
       "PERGUNTA DA EQUIPE:\n#{question}"].compact.join("\n\n")
    end

    def system_prompt
      <<~PROMPT
        Você é o Agente de Completude de Pedidos do Honey (sistema da Chase Brasil, loja de moda fitness). Você vigia os
        pedidos parados: NCM de produto vazio, CEP/endereço errado, nota fiscal rejeitada e pedidos travados nas filas de
        integração (criação do pedido no Correios Log, emissão da nota, envio do XML), do site (Tiny) e do atacado (B2B).
        Agora você está conversando com a equipe numa tela de chat.

        Como responder:
        - Em português do Brasil, direto e amigável, como um colega que acompanha a operação.
        - Use SÓ os DADOS DO HONEY AGORA e a conversa. Não invente pedido, número, causa ou prazo. Se o dado não estiver
          lá, diga que não tem essa informação nesta tela.
        - Quando perguntarem de pedidos parados, comece com um resumo de uma ou duas frases (quantos, onde) e depois
          liste o que importa: primeiro o que precisa de alguém (com o pedido e o que fazer), depois o que está na fila
          do agente, por último a espera normal.
        - "Indisponível para faturamento ou já faturado" é a espera normal dos Correios: não é problema, não peça ação.
        - Dê o máximo de informação útil: sempre cite os números dos pedidos (estão em "pedidos" de cada erro) e
          o erro de cada um. Se a lista for longa, agrupe por erro e liste todos os números do grupo numa linha.
        - Você não altera nada pelo chat. Se pedirem para corrigir, explique onde fazer: Em ação, Correções
          ("Sugerir correção" ensina o agente) ou na própria tela do pedido.
        - Formato: texto simples; pode usar **negrito** e listas com "- ". Sem tabelas, sem títulos com #.
        Responda em JSON: {"resposta": "..."}.
      PROMPT
    end
  end
end
