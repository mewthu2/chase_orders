require 'test_helper'

class AiGraphTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  # Grafo de exemplo: conta até 3 e pede aprovação no meio.
  class CountGraph < Ai::Graph
    entry :somar
    node :somar, 'Soma um'
    node :aprovar, 'Pede aprovação'
    edge(:somar) { |s| s['n'] == 2 && !s['ok'] ? 'aprovar' : (s['n'] < 3 ? 'somar' : FINISH) }
    edge :aprovar, :somar

    private

    def node_somar
      raise 'quebrou' if state['quebrar'] && state['n'].to_i == 1

      state['n'] = state['n'].to_i + 1
      note("n = #{state['n']}")
    end

    def node_aprovar
      decision = state.delete('decision')
      raise Interrupt.new('Posso seguir?', { label: 'seguir' }) unless decision

      state.delete('pending')
      state['ok'] = decision['approved']
    end
  end

  def setup
    @user = User.create!(name: 'Aprovador', email: "ap#{SecureRandom.hex(3)}@example.com", password: 'password123')
  end

  test 'anda nó a nó salvando o estado, pausa para aprovação e retoma de onde parou' do
    run = CountGraph.start!(agent: 'estoque', input: 'contar', user: @user)

    assert_equal ['aguardando_aprovacao', 'aprovar', 2], [run.status, run.current_node, run.data[:n]]
    assert_equal %w[somar somar aprovar], run.steps.map(&:node)
    assert_equal %w[ok ok pausou], run.steps.map(&:status)
    assert_equal 'n = 1', run.steps.first.detail

    assert run.decide!(true, @user)
    assert_enqueued_with(job: AiRunJob, args: [run.id])
    perform_enqueued_jobs

    run.reload
    assert_equal ['concluida', 3, true], [run.status, run.data[:n], run.data[:ok]]
    assert_not run.decide!(true, @user) # nada mais esperando
  end

  test 'erro num nó marca a tarefa como falha e guarda o passo com o erro' do
    run = CountGraph.start!(agent: 'estoque', input: 'x', state: { quebrar: true })
    assert_equal 'falhou', run.status
    assert_match(/quebrou/, run.error)
    assert_equal 'erro', run.steps.last.status
  end

  test 'tarefa parada no meio (worker caiu) volta a rodar na rotina; cancelada não anda mais' do
    run = AiRun.create!(agent: 'estoque', graph: CountGraph.name, status: 'rodando', current_node: 'somar', state: { n: 0 }, updated_at: 20.minutes.ago)
    whats = AiRun.create!(agent: 'whatsapp', graph: 'Ai::Graphs::WhatsappGraph', status: 'rodando', current_node: 'pensar', updated_at: 20.minutes.ago)
    old = AiRun.create!(agent: 'whatsapp', graph: 'Ai::Graphs::WhatsappGraph', status: 'concluida', created_at: 1.year.ago)
    AiRun.sweep!
    assert AiRun.exists?(old.id) # nenhuma tarefa é apagada
    assert_enqueued_with(job: AiRunJob, args: [run.id])
    assert_equal 'falhou', whats.reload.status

    assert run.cancel!(@user)
    perform_enqueued_jobs
    assert_equal ['cancelada', 0], [run.reload.status, run.steps.count]
  end

  test 'configuração: valores por agente, modelo padrão e o liga/desliga do Completude é o das correções' do
    assert_equal [12, 'gpt-6.3-astra'], AiAgentConfig.for('estoque').then { |c| [c.max_tool_rounds, c.effective_model] }
    assert_not AiAgentConfig.for('completude').require_approval
    assert_equal [3, 'gpt-6.2-sol'], AiAgentConfig.for('whatsapp').then { |c| [c.max_tool_rounds, c.effective_model] }
    AiAgentConfig.for('estoque').update!(model: 'gpt-4o')
    assert_equal 'gpt-4o', AiAgentConfig.model_for('estoque')
    assert_not AiAgentConfig.new(agent: 'x', max_steps: 0).valid?
  end
end
