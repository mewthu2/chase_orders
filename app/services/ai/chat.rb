module Ai
  # Chat com o Agente de Completude de Pedidos (Geral › Agentes, no card do agente). A cada pergunta, monta um
  # retrato do que está parado agora (casos do Em ação, filas com os números dos pedidos, atacado, notas rejeitadas,
  # casos abertos e correções do dia) e a IA ainda consulta, nas ferramentas (ChatTools), tudo de um pedido, cliente
  # ou produto no Honey, no Tiny, na Shopify e no Correios Log. Só consulta e responde; quem tem superpoderes
  # (users.ai_super_powers) também pode pedir que a IA faça (ChatActions), e cada ação fica em AiChatAction.
  #
  #   Ai::Chat.new(user).ask('Quais pedidos estão parados?') # grava a pergunta; o AiChatJob responde
  class Chat
    HISTORY = 10          # mensagens anteriores que vão junto, para a conversa ter contexto
    MAX_QUESTION = 1_000
    MAX_ROUNDS = 8        # rodadas de consulta (e de ação, com superpoderes) às ferramentas por pergunta
    MAX_ORDERS = 60       # pedidos listados por erro (o resto vira total)

    def initialize(user, agent = Agents::COMPLETUDE)
      @user = user
      @agent = agent
    end

    def messages = @user.ai_chat_messages.where(agent: @agent.key)

    # Grava a pergunta e manda o job responder (as consultas ao Tiny/Shopify/Correios passam dos 30s do Heroku).
    def ask(question)
      question = question.to_s.strip.first(MAX_QUESTION)
      raise ArgumentError, 'Escreva uma pergunta.' if question.blank?

      messages.create!(role: 'user', content: question).tap { |m| AiChatJob.perform_later(m.id) }
    end

    # Responde a pergunta (no job): a IA lê o retrato do Honey e pode consultar pedidos, clientes e produtos
    # nas ferramentas (ChatTools) quantas vezes precisar, até MAX_ROUNDS.
    def answer!(question_message)
      history = messages.where('id < ?', question_message.id).order(id: :desc).limit(HISTORY).to_a.reverse
      convo = [{ role: 'system', content: system_prompt },
               { role: 'system', content: "DADOS DO HONEY AGORA (JSON):\n#{JSON.generate(snapshot)}" },
               *history.map { |m| { role: m.assistant? ? 'assistant' : 'user', content: m.content.truncate(3_000) } },
               { role: 'user', content: question_message.content }]
      text = run(convo)
      messages.create!(role: 'assistant', content: text.presence || 'Não consegui montar uma resposta. Tente de novo.').tap { |m| attach_files(m) }
    rescue OpenAi::Failure => e
      messages.create!(role: 'assistant', content: "Não consegui responder agora: #{e.message}")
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

    def super_powers? = @user.ai_super_powers?

    # Ferramentas que a IA pode chamar: [definições no formato da OpenAI, ->(nome, args) { resultado em JSON }].
    def toolbox
      tools = ChatTools.new
      actions = ChatActions.new(@user, @agent.key)
      available = ChatTools.openai_tools + (super_powers? ? ChatActions.openai_tools : [])
      [available, ->(name, args) { ChatActions.action?(name) ? actions.call(name, args) : tools.call(name, args) }]
    end

    # Arquivos gerados durante a resposta (o chat de estoque anexa planilhas e PDFs).
    def attach_files(_message); end

    def max_rounds = MAX_ROUNDS

    def run(convo)
      available, call_tool = toolbox
      max_rounds.times do
        reply = OpenAi.chat(messages: convo, tools: available)
        calls = Array(reply['tool_calls'])
        return reply['content'].to_s.strip if calls.empty?

        convo << { role: 'assistant', content: reply['content'], tool_calls: calls }
        calls.each do |call|
          args = (JSON.parse(call.dig('function', 'arguments').to_s) rescue {})
          result = call_tool.call(call.dig('function', 'name'), args)
          convo << { role: 'tool', tool_call_id: call['id'], content: result }
        end
      end
      OpenAi.chat(messages: convo + [{ role: 'system', content: 'Responda agora com o que já consultou.' }])['content'].to_s.strip
    end

    def system_prompt
      <<~PROMPT
        Você é o Agente de Completude de Pedidos do Honey (sistema da Chase Brasil, loja de moda fitness). Você vigia os
        pedidos parados: NCM de produto vazio, CEP/endereço errado, nota fiscal rejeitada e pedidos travados nas filas de
        integração (criação do pedido no Correios Log, emissão da nota, envio do XML), do site (Tiny) e do atacado (B2B).
        Agora você está conversando com a equipe numa tela de chat.

        Como responder:
        - Em português do Brasil, direto e amigável, como um colega que acompanha a operação.
        - Use os DADOS DO HONEY AGORA, a conversa e as FERRAMENTAS. Quando falarem de um pedido, cliente, pedido de
          atacado ou produto, CONSULTE nas ferramentas antes de responder (tem tudo: histórico no Honey, Tiny, Shopify,
          Correios Log, cliente, itens, nota, rastreio). Pode consultar vários. Não invente pedido, número, causa ou
          prazo: se nem as ferramentas trouxerem o dado, diga isso.
        - Quando perguntarem de pedidos parados, comece com um resumo de uma ou duas frases (quantos, onde) e depois
          liste o que importa: primeiro o que precisa de alguém (com o pedido e o que fazer), depois o que está na fila
          do agente, por último a espera normal.
        - "Indisponível para faturamento ou já faturado" é a espera normal dos Correios: não é problema, não peça ação.
        - Dê o máximo de informação útil: sempre cite os números dos pedidos (estão em "pedidos" de cada erro) e
          o erro de cada um. Se a lista for longa, agrupe por erro e liste todos os números do grupo numa linha.
        #{super_powers? ? super_powers_rules : read_only_rule}
        - Formato: texto simples; pode usar **negrito** e listas com "- ". Sem tabelas, sem títulos com #.
      PROMPT
    end

    def read_only_rule
      <<~RULE.strip
        - Você não altera nada pelo chat. Se pedirem para corrigir, explique onde fazer: Em ação, Correções
          ("Sugerir correção" ensina o agente) ou na própria tela do pedido.
      RULE
    end

    def super_powers_rules
      <<~RULE.strip
        - SUPERPODERES: #{@user.name} pode pedir que você FAÇA. Você tem ferramentas de ação (corrigir endereço do
          pedido, liberar a nota corrigida no Tiny, emitir a nota, criar o pedido no Correios, enviar o XML, buscar o
          rastreio, mudar a situação no Tiny, gravar NCM, ensinar regra). Quando a pessoa pedir uma ação, consulte o
          pedido se precisar e EXECUTE: não mande a pessoa fazer o que a ferramenta faz. Encadeie as etapas quando
          fizer sentido (ex.: corrigir o endereço e criar o pedido no Correios).
        - Se a ação não foi pedida, só sugerida por você, pergunte antes ("Quer que eu faça?"). Se o pedido for
          ambíguo (qual pedido, qual valor), pergunte antes de agir.
        - Depois de agir, diga o que fez e o resultado real que a ferramenta devolveu (inclusive erro). Nunca diga
          que fez algo que a ferramenta não confirmou.
        - Limite do Tiny: a API não exclui, não altera e não cria outra nota de um pedido. Nesse caso faça o que der
          (ex.: grave o endereço certo no Honey), diga exatamente o que digitar na nota no Tiny e ofereça liberar a
          nota e emitir de novo assim que a pessoa avisar que corrigiu.
      RULE
    end
  end
end
