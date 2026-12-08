# Chat por agente: cada conversa é com um agente (Ai::Agents, pela chave). As que já existem são do Agente de
# Completude de Pedidos. Segura para rodar a qualquer momento.
class AddAgentToAiChatMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_chat_messages, :agent, :string, null: false, default: 'completude' unless column_exists?(:ai_chat_messages, :agent)
    add_index :ai_chat_messages, %i[user_id agent id], if_not_exists: true
  end
end
