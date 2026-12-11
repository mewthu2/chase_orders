# Motor de tarefas dos agentes (grafo no estilo LangGraph, em Ruby):
#   ai_agent_configs  configuração de cada agente (modelo, limites, aprovação), uma linha por agente
#   ai_runs           uma tarefa/execução de um agente: estado salvo a cada passo (retoma de onde parou)
#   ai_run_steps      cada passo (nó do grafo) que a tarefa executou
# Segura para rodar a qualquer momento (if_not_exists).
class CreateAiRunsAndAgentConfigs < ActiveRecord::Migration[8.0]
  def change
    create_table :ai_agent_configs, if_not_exists: true do |t|
      t.string :agent, null: false
      t.boolean :enabled, null: false, default: true
      t.string :model
      t.integer :max_steps, null: false, default: 8
      t.integer :max_tool_rounds, null: false, default: 8
      t.boolean :require_approval, null: false, default: true
      t.timestamps
      t.index :agent, unique: true
    end

    create_table :ai_runs, if_not_exists: true do |t|
      t.string :agent, null: false
      t.string :graph, null: false
      t.bigint :user_id
      t.string :status, null: false, default: 'rodando'
      t.string :current_node
      t.text :input
      t.text :output, size: :medium
      t.json :state
      t.integer :steps_count, null: false, default: 0
      t.text :error
      t.string :subject_type
      t.bigint :subject_id
      t.datetime :finished_at
      t.timestamps
      t.index %i[agent id]
      t.index %i[status updated_at]
      t.index %i[subject_type subject_id]
    end

    create_table :ai_run_steps, if_not_exists: true do |t|
      t.bigint :ai_run_id, null: false
      t.string :node, null: false
      t.string :title
      t.string :status, null: false, default: 'rodando'
      t.text :detail
      t.integer :duration_ms
      t.timestamps
      t.index :ai_run_id
    end
  end
end
