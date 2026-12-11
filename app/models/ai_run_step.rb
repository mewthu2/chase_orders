# Um passo (nó do grafo) de uma tarefa de agente: o que fez, quanto levou e se deu certo.
class AiRunStep < ApplicationRecord
  STATUSES = { 'rodando' => ['Rodando', 'blue'], 'ok' => ['Feito', 'green'], 'pausou' => ['Esperando aprovação', 'yellow'],
               'erro' => ['Erro', 'red'] }.freeze

  belongs_to :ai_run
end
