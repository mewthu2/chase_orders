# Melhorias Honey: qualquer usuário sugere uma melhoria do sistema (link da tela, prints e observações)
# pelo botão do cabeçalho; só admins veem todas e respondem.
class CreateHoneySuggestions < ActiveRecord::Migration[8.1]
  def up
    return if table_exists?(:honey_suggestions)

    create_table :honey_suggestions do |t|
      t.references :user, null: false
      t.string :link, limit: 1000
      t.text :notes
      t.string :status, null: false, default: 'nova'
      t.text :response
      t.references :responded_by
      t.datetime :responded_at
      t.timestamps
    end
    add_index :honey_suggestions, :status
  end

  def down
    drop_table :honey_suggestions, if_exists: true
  end
end
