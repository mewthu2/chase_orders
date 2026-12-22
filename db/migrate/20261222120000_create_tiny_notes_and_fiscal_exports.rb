# Todas as Notas Fiscais (Financeiro): notas emitidas pelo Tiny guardadas no Honey, os meses já lidos de cada
# conta e os downloads em lote.
class CreateTinyNotesAndFiscalExports < ActiveRecord::Migration[8.1]
  def change
    create_table :tiny_notes do |t|
      t.string :account, limit: 4, null: false
      t.bigint :tiny_id, null: false
      t.references :company, foreign_key: true
      t.integer :number, null: false
      t.integer :series, null: false, default: 1
      t.integer :status, null: false
      t.string :kind, limit: 20, null: false
      t.string :access_key, limit: 44
      t.string :order_number
      t.string :customer_name
      t.decimal :total_value, precision: 14, scale: 2, null: false, default: 0
      t.datetime :issued_at, null: false
      t.string :operation_nature
      t.string :cfop_summary
      t.string :protocol
      t.string :payment_method, limit: 2
      t.string :xml_state, limit: 10, null: false, default: 'pendente'
      t.integer :xml_attempts, null: false, default: 0
      t.string :xml_error
      t.timestamps
      t.index %i[account tiny_id], unique: true
      t.index :issued_at
      t.index :access_key
      t.index %i[xml_state issued_at]
    end

    create_table :tiny_note_months do |t|
      t.string :account, limit: 4, null: false
      t.date :month, null: false
      t.integer :notes_count, null: false, default: 0
      t.datetime :listed_at
      t.timestamps
      t.index %i[account month], unique: true
    end

    create_table :fiscal_exports do |t|
      t.references :user, null: false, foreign_key: true
      t.string :status, limit: 12, null: false, default: 'na_fila'
      t.string :title, null: false
      t.json :filters
      t.boolean :danfe, null: false, default: false
      t.integer :total, null: false, default: 0
      t.integer :done, null: false, default: 0
      t.integer :missing, null: false, default: 0
      t.string :error, limit: 500
      t.datetime :finished_at
      t.timestamps
    end

    add_index :fiscal_notes, :access_key
  end
end
