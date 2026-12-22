# Notas Fiscais avulsas (sem pedido de origem): marca a nota, guarda o destinatário, a chave da nota de entrada
# (devolução a fornecedor) e o que foi digitado, para corrigir e gerar de novo. Seguro para rodar a qualquer momento.
class AddStandaloneToFiscalNotes < ActiveRecord::Migration[8.1]
  def change
    add_column :fiscal_notes, :standalone, :boolean, default: false, null: false unless column_exists?(:fiscal_notes, :standalone)
    add_column :fiscal_notes, :standalone_data, :json unless column_exists?(:fiscal_notes, :standalone_data)
    add_column :fiscal_notes, :recipient_name, :string unless column_exists?(:fiscal_notes, :recipient_name)
    add_column :fiscal_notes, :reference_key, :string, limit: 44 unless column_exists?(:fiscal_notes, :reference_key)
    add_index :fiscal_notes, :reference_key, if_not_exists: true
  end
end
