# Quando o Agente de Completude de Pedidos não consegue corrigir o endereço sozinho, chama o cliente no WhatsApp
# do suporte pedindo para confirmar o endereço, e lê a resposta. Segura para rodar a qualquer momento.
class CreateAiCustomerContacts < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_customer_contacts, if_not_exists: true do |t|
      t.string :tiny_order_id, null: false
      t.string :order_number
      t.bigint :ai_fix_id
      t.bigint :conversation_id
      t.bigint :message_id
      t.bigint :reply_message_id
      t.string :customer_name
      t.string :phone
      t.json :address
      t.string :status, null: false
      t.string :error
      t.datetime :sent_at
      t.datetime :replied_at
      t.timestamps
    end
    add_index :ai_customer_contacts, :tiny_order_id, unique: true, if_not_exists: true
    add_index :ai_customer_contacts, :conversation_id, if_not_exists: true
    add_index :ai_customer_contacts, :status, if_not_exists: true

    add_column :ai_agent_settings, :whatsapp_enabled, :boolean, default: true, null: false unless column_exists?(:ai_agent_settings, :whatsapp_enabled)
    add_column :ai_agent_settings, :whatsapp_connection_id, :bigint unless column_exists?(:ai_agent_settings, :whatsapp_connection_id)
    add_column :ai_agent_settings, :whatsapp_message, :text unless column_exists?(:ai_agent_settings, :whatsapp_message)
  end
end
