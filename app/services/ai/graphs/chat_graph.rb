module Ai
  module Graphs
    # Grafo dos agentes de chat (Completude e Especialista do Honey). A pergunta entra em "agir": a IA consulta as
    # ferramentas e responde direto, como sempre. Se o pedido for complexo, ela chama planejar_tarefa e a tarefa
    # vira um plano em passos:
    #
    #   agir ──(resposta direta)──────────────────────────────► responder ─► fim
    #     └─(planejou)─► passo ─► passo ─► … ─► revisar ─(faltou algo)─► passo …
    #                                              └─(completo)─► responder ─► fim
    #
    # Ação que altera dados (superpoderes) pausa a tarefa até alguém aprovar, se a configuração pedir aprovação.
    # O estado (conversa com a IA, plano, resultado de cada passo, arquivos) fica salvo a cada passo.
    class ChatGraph < Graph
      PLAN_TOOL = {
        type: 'function',
        function: {
          name: 'planejar_tarefa',
          description: 'Use SÓ quando o pedido for complexo e precisar de vários passos (levantar dados de várias fontes, cruzar, ' \
                       'conferir, montar relatório; ou várias ações em sequência). Pergunta direta: responda sem planejar. ' \
                       'Depois de planejar, cada passo é executado em ordem com as ferramentas e no fim você responde.',
          parameters: { type: 'object', additionalProperties: false, required: %w[objetivo passos],
                        properties: { objetivo: { type: 'string', description: 'O que a pessoa quer no fim, em uma frase.' },
                                      passos: { type: 'array', items: { type: 'string' }, description: 'Passos concretos, em ordem (2 a 8).' } } }
        }
      }.freeze

      REVIEW_SCHEMA = {
        type: 'object', additionalProperties: false, required: %w[completo motivo passos_extras],
        properties: { completo: { type: 'boolean' }, motivo: { type: 'string' }, passos_extras: { type: 'array', items: { type: 'string' } } }
      }.freeze

      entry :agir
      node :agir, 'Entende o pedido e consulta'
      node :passo, 'Executa um passo do plano'
      node :revisar, 'Confere se o plano deu conta do pedido'
      node :responder, 'Escreve a resposta'

      edge(:agir) { |s| s['plan'].present? ? 'passo' : 'responder' }
      edge(:passo) { |s| s['step'].to_i < Array(s['plan']).size ? 'passo' : 'revisar' }
      edge(:revisar) { |s| s['step'].to_i < Array(s['plan']).size ? 'passo' : 'responder' }
      edge :responder, FINISH

      def self.start_for!(question)
        agent = Agents.find(question.agent) || Agents::COMPLETUDE
        start!(agent:, input: question.content, user: question.user, subject: question, inline: true)
      end

      def agent = (@agent ||= Agents.find(run.agent) || Agents::COMPLETUDE)
      def question = run.subject
      def chat = (@chat ||= agent.chat_class.new(run.user, agent))

      def on_failure(error)
        reply!("Não consegui responder agora: #{error.message.truncate(200)}")
      end

      def on_cancel = reply!("Tarefa cancelada. #{run.error}")

      private

      # ---- nós ----

      def node_agir
        state['convo'] ||= base_messages
        content = tool_loop('convo')
        if state['plan'].present?
          state.delete('convo') # o plano segue em conversas próprias por passo
          note("Planejou #{state['plan'].size} passos: #{state['plan'].each_with_index.map { |p, i| "#{i + 1}. #{p}" }.join(' · ')}")
        else
          state['answer'] = content
          note(content.to_s.truncate(300))
        end
      end

      def node_passo
        i = state['step'].to_i
        state['step_convo'] ||= base_messages + [{ 'role' => 'user', 'content' => step_prompt(i) }]
        result = tool_loop('step_convo').to_s
        (state['notes'] ||= []) << { 'passo' => state['plan'][i], 'resultado' => result.truncate(6_000) }
        state['step'] = i + 1
        state.delete('step_convo')
        state.delete('step_convo_rounds')
        keep_files!
        note("Passo #{i + 1} de #{state['plan'].size}: #{state['plan'][i]}\n→ #{result.truncate(600)}")
      end

      def node_revisar
        state['reviews'] = state['reviews'].to_i + 1
        room = config.max_steps - state['plan'].size
        if room <= 0 || state['reviews'] > 2
          return note('Limite de passos atingido: responde com o que já tem.')
        end

        review = OpenAi.json(system: 'Você confere se um plano de trabalho já respondeu ao pedido. Seja exigente, mas só peça passos extras se ' \
                                     'faltar algo concreto. Responda em português.',
                             user: "PEDIDO: #{run.input}\nOBJETIVO: #{state['goal']}\n\nRESULTADOS DOS PASSOS:\n#{notes_text}",
                             schema: REVIEW_SCHEMA, name: 'revisao', model: config.effective_model)
        extras = Array(review['passos_extras']).map(&:to_s).compact_blank.first(room)
        if review['completo'] || extras.empty?
          note("Completo: #{review['motivo']}")
        else
          state['plan'] += extras
          note("Faltou: #{review['motivo']} Passos extras: #{extras.join(' · ')}")
        end
      end

      def node_responder
        text = state['answer'].presence || compose
        text = 'Não consegui montar uma resposta. Tente de novo.' if text.blank?
        keep_files!
        reply!(text, files: Array(state['files']))
        run.update!(output: text)
        note(text.truncate(300))
      end

      # ---- apoio ----

      def base_messages
        history = question ? chat.messages.where('id < ?', question.id).order(id: :desc).limit(Chat::HISTORY).to_a.reverse : []
        [{ 'role' => 'system', 'content' => "#{chat.send(:system_prompt)}\n#{graph_rules}" },
         { 'role' => 'system', 'content' => "DADOS DO HONEY AGORA (JSON):\n#{snapshot_json}" },
         *history.map { |m| { 'role' => m.assistant? ? 'assistant' : 'user', 'content' => m.content.truncate(3_000) } },
         { 'role' => 'user', 'content' => run.input }]
      end

      # O retrato do Honey sai uma vez por execução (no Completude ele confere as filas, que é caro).
      def snapshot_json = (@snapshot_json ||= JSON.generate(chat.snapshot))

      def graph_rules
        approval = actions? && config.require_approval
        <<~RULES
          ## Tarefas em passos
          - Pedido complexo (vários levantamentos, cruzamentos, conferências, relatório ou várias ações em sequência): chame
            planejar_tarefa com até #{config.max_steps} passos concretos. Cada passo é executado em ordem e no fim você responde
            com tudo. Pergunta direta: responda sem planejar.
          #{'- Ações que alteram dados esperam a aprovação de alguém na tela antes de rodar: peça a ação normalmente; se for recusada, siga sem ela e diga o que ficou pendente.' if approval}
        RULES
      end

      def step_prompt(i)
        <<~PROMPT
          Você está executando a tarefa acima em passos.
          OBJETIVO: #{state['goal']}
          PLANO: #{state['plan'].each_with_index.map { |p, n| "#{n + 1}. #{p}" }.join(' | ')}
          #{"RESULTADOS ATÉ AGORA:\n#{notes_text}" if Array(state['notes']).any?}
          Faça agora SOMENTE o passo #{i + 1}: #{state['plan'][i]}
          Use as ferramentas. No fim, escreva o resultado deste passo com os dados concretos (números, pedidos, SKUs, ids de conjunto
          de dados e de arquivos gerados), sem conversar com a pessoa: a resposta final vem depois.
        PROMPT
      end

      def notes_text
        Array(state['notes']).each_with_index.map { |n, i| "#{i + 1}. #{n['passo']}\n#{n['resultado']}" }.join("\n\n")
      end

      def compose
        messages = base_messages + [{ 'role' => 'system', 'content' => "RESULTADOS DOS PASSOS DA TAREFA:\n#{notes_text}" },
                                    { 'role' => 'user', 'content' => 'Responda agora ao meu pedido com base nos resultados acima, completo e ' \
                                                                     'organizado. Os arquivos gerados já vão anexados: só diga que estão anexados.' }]
        OpenAi.chat(messages:, model: config.effective_model)['content'].to_s.strip
      end

      def tools_and_caller = (@tools_and_caller ||= chat.send(:toolbox))
      def max_rounds = [config.max_tool_rounds, 1].max
      def actions? = agent.key == 'completude' && run.user&.ai_super_powers?
      def needs_approval?(name) = config.require_approval && ChatActions.action?(name)

      # A IA consulta as ferramentas até responder. key: onde a conversa está no estado ('convo' ou 'step_convo').
      def tool_loop(key)
        convo = state[key]
        resume_pending!(key) if state['pending']
        return nil if key == 'convo' && state['plan'].present?

        tools = tools_and_caller.first
        tools += [PLAN_TOOL] if key == 'convo'
        while state["#{key}_rounds"].to_i < max_rounds
          reply = OpenAi.chat(messages: convo, tools:, model: config.effective_model)
          calls = Array(reply['tool_calls'])
          return reply['content'].to_s.strip if calls.empty?

          state["#{key}_rounds"] = state["#{key}_rounds"].to_i + 1
          convo << { 'role' => 'assistant', 'content' => reply['content'], 'tool_calls' => calls }
          run_calls(key, calls)
          return nil if key == 'convo' && state['plan'].present?
        end
        OpenAi.chat(messages: convo + [{ 'role' => 'system', 'content' => 'Responda agora com o que já consultou.' }],
                    model: config.effective_model)['content'].to_s.strip
      end

      def run_calls(key, calls)
        calls.each_with_index do |call, i|
          name = call.dig('function', 'name').to_s
          args = (JSON.parse(call.dig('function', 'arguments').to_s) rescue {})
          if name == 'planejar_tarefa'
            plan!(args)
            answer(key, call, { feito: 'Plano registrado. Os passos rodam em seguida.' }.to_json)
          elsif needs_approval?(name)
            raise Interrupt.new("Quer #{describe(name, args)}. Esperando alguém aprovar.",
                                { key:, call:, rest: calls[(i + 1)..], tool: name, args:, label: describe(name, args) })
          else
            answer(key, call, tools_and_caller.last.call(name, args))
          end
        end
      end

      # A tarefa voltou da pausa: roda (ou recusa) a ação pendente e as chamadas que vinham depois dela.
      def resume_pending!(key)
        pending = state.delete('pending')
        decision = state.delete('decision') || {}
        call = pending['call']
        result = if decision['approved']
                   tools_and_caller.last.call(call.dig('function', 'name'), pending['args'] || {})
                 else
                   { recusado: "#{decision['by'] || 'Alguém'} recusou esta ação. Não foi feita." }.to_json
                 end
        answer(key, call, result)
        (state['approvals'] ||= []) << { 'acao' => pending['label'], 'aprovada' => decision['approved'] ? true : false, 'por' => decision['by'] }
        run_calls(key, Array(pending['rest']))
      end

      def answer(key, call, content)
        state[key] << { 'role' => 'tool', 'tool_call_id' => call['id'], 'content' => content.to_s }
      end

      def plan!(args)
        steps = Array(args['passos']).map(&:to_s).compact_blank.first(config.max_steps)
        steps = [run.input.to_s.truncate(300)] if steps.empty?
        state.merge!('plan' => steps, 'goal' => args['objetivo'].to_s, 'step' => 0, 'notes' => [])
      end

      def describe(name, args)
        details = args.to_h.map { |k, v| "#{k.to_s.tr('_', ' ')}: #{v}" }.join(', ')
        "#{name.tr('_', ' ')}#{" (#{details})" if details.present?}"
      end

      # Planilhas e PDFs gerados até aqui viram arquivos guardados (a tarefa pode retomar em outro worker).
      def keep_files!
        files = chat.take_files
        return if files.empty?

        state['files'] = Array(state['files']) + files.map { |f| ActiveStorage::Blob.create_and_upload!(**f).signed_id }
      end

      def reply!(text, files: [])
        return unless question.is_a?(AiChatMessage)

        message = question.user.ai_chat_messages.create!(role: 'assistant', agent: question.agent, content: text)
        message.files.attach(files) if files.any?
        message
      end
    end
  end
end
