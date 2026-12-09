# Superpoderes no chat com o agente: quem tem pode pedir que a IA faça (corrigir endereço, emitir a nota, criar o
# pedido no Correios, enviar o XML...), não só consultar. Cada ação fica registrada em ai_chat_actions.
class AddAiSuperPowers < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :ai_super_powers, :boolean, default: false, null: false unless column_exists?(:users, :ai_super_powers)
    return if table_exists?(:ai_chat_actions)

    create_table :ai_chat_actions do |t|
      t.references :user, null: false
      t.string :agent, null: false, default: 'completude'
      t.string :tool, null: false
      t.json :args
      t.boolean :ok, null: false, default: false
      t.text :result
      t.string :tiny_order_id
      t.timestamps
    end
    add_index :ai_chat_actions, :tiny_order_id
  end

  def down
    drop_table :ai_chat_actions, if_exists: true
    remove_column :users, :ai_super_powers if column_exists?(:users, :ai_super_powers)
  end
end
