# Chat com o Agente de Completude de Pedidos (ADM › Agentes): perguntas e respostas de cada usuário.
# Segura para rodar a qualquer momento.
class CreateAiChatMessages < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_chat_messages, if_not_exists: true do |t|
      t.bigint :user_id, null: false
      t.string :role, null: false
      t.text :content, null: false
      t.timestamps
    end
    add_index :ai_chat_messages, [:user_id, :id], if_not_exists: true
  end
end
