class CreateStockEntryPreviews < ActiveRecord::Migration[8.1]
  def change
    create_table :stock_entry_item_links do |t|
      t.references :stock_entry_item, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.references :product, foreign_key: true
      t.references :user, foreign_key: { on_delete: :nullify }
      t.string :ignored_reason
      t.boolean :remember, default: false, null: false
      t.timestamps
    end

    create_table :stock_entry_simulations do |t|
      t.references :stock_entry, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.references :user, foreign_key: { on_delete: :nullify }
      t.timestamps
    end
  end
end
