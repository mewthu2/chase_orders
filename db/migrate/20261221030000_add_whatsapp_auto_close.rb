class AddWhatsappAutoClose < ActiveRecord::Migration[8.1]
  def change
    add_column :whatsapp_conversations, :auto_closed_at, :datetime
    add_index :whatsapp_conversations, [:connection_id, :state, :last_message_at], name: 'idx_wa_open_by_age'
  end
end
