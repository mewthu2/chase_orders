# Roda (ou retoma) uma tarefa de agente no worker dos agentes (fila "agents", processo próprio no Heroku): uma
# tarefa longa nunca segura as rotinas de pedido.
class AiRunJob < ActiveJob::Base
  queue_as :agents

  def perform(run_id)
    run = AiRun.find_by(id: run_id)
    return unless run&.status == 'rodando'

    run.graph_class.new(run).resume!
  end
end
