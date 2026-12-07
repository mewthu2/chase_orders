# Avisos do Agente de Completude de Pedidos: o que ele não conseguiu resolver vai, por WebSocket (ActionCable),
# para quem a configuração do agente manda (padrão: os administradores). Segura para rodar a qualquer momento.
class CreateAiAlerts < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_alerts, if_not_exists: true do |t|
      t.bigint :user_id, null: false
      t.bigint :ai_fix_id, null: false
      t.datetime :read_at
      t.timestamps
    end
    add_index :ai_alerts, [:user_id, :read_at], if_not_exists: true
    add_index :ai_alerts, :ai_fix_id, if_not_exists: true
    # Quem recebe os avisos (ids de usuários). Vazio: todos os administradores.
    add_column :ai_agent_settings, :alert_user_ids, :json unless column_exists?(:ai_agent_settings, :alert_user_ids)
  end
end
