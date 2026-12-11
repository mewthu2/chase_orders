module Ai
  module Graphs
    # Grafo do agente de atendimento do WhatsApp (Whatsapp::Agent). Roda na hora, na thread do job da conversa,
    # para não atrasar a resposta ao cliente:
    #
    #   pensar ─(quer consultar)─► consultar ─► pensar …  (até o limite de consultas)
    #     └─(decidiu)─► decidir ─► fim
    #
    # Para não encher o banco (uma tarefa por mensagem de cliente), só a decisão e as consultas ficam salvas;
    # a conversa com a IA fica em memória.
    class WhatsappGraph < Graph
      entry :pensar
      node :pensar, 'Lê a conversa e pensa'
      node :consultar, 'Consulta (pedido, rastreio, produto...)'
      node :decidir, 'Decide: responder, finalizar, deixar para a equipe ou esperar'

      edge(:pensar) { |s| s['wants_tools'] ? 'consultar' : 'decidir' }
      edge :consultar, :pensar
      edge :decidir, FINISH

      def persisted_state = state.slice('rounds', 'decision', 'consultas')

      private

      def agent = context.fetch(:agent)
      def tools = context.fetch(:tools)
      def body = context.fetch(:body)
      def max_rounds = config.max_tool_rounds

      def node_pensar
        rounds = state['rounds'].to_i
        body[:tool_choice] = 'none' if tools.any? && rounds >= max_rounds
        message = agent.send(:request, body)
        calls = Array(message['tool_calls'])
        if calls.empty? || rounds >= max_rounds
          state['wants_tools'] = false
          context[:content] = message['content'].to_s
          note('Decidiu sem precisar de mais consultas.')
        else
          state['wants_tools'] = true
          context[:calls] = calls
          body[:messages] << { role: 'assistant', content: message['content'], tool_calls: calls }
          note("Quer consultar: #{calls.map { |c| c.dig('function', 'name') }.join(', ')}")
        end
      end

      def node_consultar
        state['rounds'] = state['rounds'].to_i + 1
        names = context.delete(:calls).map do |call|
          result = tools.call(call.dig('function', 'name'), call.dig('function', 'arguments'))
          body[:messages] << { role: 'tool', tool_call_id: call['id'], content: result.to_json }
          call.dig('function', 'name')
        end
        (state['consultas'] ||= []).concat(names)
        note("Consultou: #{names.join(', ')}")
      end

      def node_decidir
        decision = agent.send(:parse, context[:content].to_s)
        decision.tools = tools.used
        context[:decision] = decision
        state['decision'] = decision.to_h.except(:tools).transform_keys(&:to_s)
        run.update!(output: decision.reply.to_s)
        note("#{decision.action}: #{decision.reason.presence || decision.question}".truncate(500))
      end
    end
  end
end
