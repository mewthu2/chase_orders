module Ai
  # Motor de tarefas dos agentes, no modelo do LangGraph, em Ruby: um grafo de nós (passos) ligados por arestas,
  # com um estado que passa de nó em nó e fica salvo no banco (AiRun) depois de cada passo.
  #
  # - Cada nó é um método "node_<nome>" que lê e muda `state` (Hash com chaves string).
  # - As arestas dizem o próximo nó: fixo (`edge :a, :b`) ou calculado pelo estado (`edge(:a) { |s| ... }`).
  # - Retoma de onde parou: se o worker reiniciar, o AiRunJob continua do nó salvo.
  # - Pausa para aprovação: um nó levanta Interrupt e a tarefa espera alguém aprovar (AiRun#decide!); ao seguir,
  #   o mesmo nó roda de novo e encontra a decisão em state['decision'].
  #
  #   class MeuGrafo < Ai::Graph
  #     entry :buscar
  #     node :buscar, 'Busca os dados';  edge :buscar, :resumir
  #     node :resumir, 'Resume';         edge :resumir, FINISH
  #   end
  #   MeuGrafo.start!(agent: 'estoque', input: 'pergunta')
  class Graph
    FINISH = 'fim'
    MAX_NODES = 80 # trava de segurança contra laço infinito numa mesma execução

    # Pausa a tarefa esperando aprovação. data: o que mostrar e guardar (vai para state['pending']).
    class Interrupt < StandardError
      attr_reader :data

      def initialize(message, data = {})
        super(message)
        @data = data
      end
    end

    class << self
      def nodes = (@nodes ||= {})
      def routes = (@routes ||= {})

      def entry(name = nil)
        name ? (@entry = name.to_s) : @entry
      end

      def node(name, title) = nodes[name.to_s] = title

      def edge(from, to = nil, &router)
        routes[from.to_s] = to ? ->(_state) { to } : router
      end

      # Cria a tarefa e roda: inline (na hora, nesta thread) ou no worker dos agentes.
      def start!(agent:, input:, user: nil, subject: nil, state: {}, inline: true, context: {})
        run = AiRun.create!(agent: agent.respond_to?(:key) ? agent.key : agent.to_s, graph: name, user:, subject:,
                            input: input.to_s.first(60_000), status: 'rodando', current_node: entry, state: state.deep_stringify_keys)
        inline ? new(run, context).resume! : AiRunJob.perform_later(run.id)
        run
      end
    end

    attr_reader :run, :state, :context

    def initialize(run, context = {})
      @run = run
      @context = context
      @state = (run.state || {}).deep_stringify_keys
    end

    def config = (@config ||= AiAgentConfig.for(run.agent))

    # Roda nó a nó até terminar, pausar ou falhar. Só um worker por tarefa de cada vez.
    def resume!
      return run unless claim!

      begin
        walk!
      ensure
        release!
      end
      run
    end

    # O que fica salvo no banco (os grafos com muito volume guardam menos).
    def persisted_state = state

    # Ganchos para cada grafo.
    def on_finish; end
    def on_failure(_error); end
    def on_pause; end

    private

    def walk!
      count = 0
      loop do
        return if AiRun.where(id: run.id).pick(:status) != 'rodando' # cancelada no meio

        node = run.current_node.to_s
        return finish! if node == FINISH
        raise "Passos demais numa execução (#{MAX_NODES})." if (count += 1) > MAX_NODES

        @note = nil
        step = run.steps.create!(node:, title: self.class.nodes[node] || node, status: 'rodando')
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        elapsed = -> { ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round }
        begin
          send("node_#{node}")
        rescue Interrupt => e
          state['pending'] = e.data.deep_stringify_keys if e.data.present?
          save!(status: 'aguardando_aprovacao')
          step.update!(status: 'pausou', detail: e.message.truncate(2_000), duration_ms: elapsed.call)
          on_pause
          return
        rescue StandardError => e
          step.update!(status: 'erro', detail: "#{e.class.name.demodulize}: #{e.message}".truncate(2_000), duration_ms: elapsed.call)
          raise
        end
        next_node = self.class.routes.fetch(node) { raise "Nó #{node} sem saída no grafo." }.call(state).to_s
        save!(current_node: next_node, steps_count: run.steps_count + 1)
        step.update!(status: 'ok', detail: @note.to_s.truncate(4_000).presence, duration_ms: elapsed.call)
      end
    rescue StandardError => e
      Rails.logger.error("[Ai::Graph] tarefa #{run.id} (#{self.class.name}): #{e.class} #{e.message}")
      save!(status: 'falhou', error: "#{e.class.name.demodulize}: #{e.message}".truncate(2_000), finished_at: Time.current)
      on_failure(e)
    end

    def finish!
      save!(status: 'concluida', finished_at: Time.current)
      on_finish
    end

    # Texto que aparece no passo (tela Tarefas).
    def note(text) = (@note = text)

    def save!(**attrs)
      run.update!(state: persisted_state, **attrs)
    end

    def lock_key = "ai_run:#{Rails.env}:#{run.id}"

    def claim!
      return true if Rails.env.test? || !(defined?($redis) && $redis)

      $redis.set(lock_key, Process.pid, nx: true, ex: 15.minutes.to_i)
    rescue StandardError
      true # sem Redis: segue (no pior caso dois workers repetem um passo)
    end

    def release!
      $redis.del(lock_key) if !Rails.env.test? && defined?($redis) && $redis
    rescue StandardError
      nil
    end
  end
end
