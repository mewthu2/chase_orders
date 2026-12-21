class CreateSupplierReturns < ActiveRecord::Migration[8.1]
  def change
    create_table :supplier_returns do |t|
      t.references :stock_entry, null: false, foreign_key: true
      t.references :fiscal_note, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.references :user, foreign_key: { on_delete: :nullify }
      t.string :reason, null: false
      t.json :lines, null: false
      t.timestamps
    end
  end
end
