class CreateStockEntryConfirmations < ActiveRecord::Migration[8.1]
  def change
    create_table :stock_entry_confirmations do |t|
      t.references :stock_entry, null: false, index: { unique: true }, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.datetime :issued_at, null: false
      t.timestamps
    end

    create_table :stock_entry_product_changes do |t|
      t.references :stock_entry_confirmation, null: false, foreign_key: true, index: false
      t.references :product, null: false, foreign_key: true
      t.string :sku, null: false
      t.decimal :quantity, precision: 20, scale: 4, null: false
      t.decimal :invoice_cost, precision: 16, scale: 6, null: false
      t.string :previous_cost
      t.string :resulting_cost
      t.string :previous_ncm
      t.string :resulting_ncm
      t.string :ncm_note, null: false
      t.references :newer_entry, foreign_key: { to_table: :stock_entries }
      t.timestamps
      t.index %i[stock_entry_confirmation_id product_id], unique: true, name: 'idx_entry_confirmation_product'
    end
  end
end
