class AddRemovedAtToWhatsappConnections < ActiveRecord::Migration[8.1]
  # Número removido em Números conectados: some das telas, mas as conversas e mensagens ficam no histórico.
  def change
    add_column :whatsapp_connections, :removed_at, :datetime unless column_exists?(:whatsapp_connections, :removed_at)
  end
end
