# Retrato do estoque do armazém do atacado (Log02, conta 2 do Correios), produto a produto. O Correios só
# responde o saldo de um SKU por vez, então uma rotina consulta todos e grava aqui; o relatório lê daqui.
class CreateLog02StockItems < ActiveRecord::Migration[8.1]
  def change
    create_table :log02_stock_items, if_not_exists: true do |t|
      t.string :sku, null: false
      t.references :product, foreign_key: false, index: true
      t.integer :total
      t.integer :reserved
      t.integer :available
      t.string :error, limit: 255
      t.datetime :checked_at, null: false
      t.timestamps
    end
    add_index :log02_stock_items, :sku, unique: true, if_not_exists: true

    # Andamento de cada atualização (quem pediu, quantos SKUs, quantos falharam).
    create_table :log02_stock_refreshes, if_not_exists: true do |t|
      t.references :user, foreign_key: false, index: true
      t.string :status, null: false, default: 'running'
      t.integer :total, null: false, default: 0
      t.integer :done, null: false, default: 0
      t.integer :failed, null: false, default: 0
      t.datetime :started_at
      t.datetime :finished_at
      t.string :error, limit: 500
      t.timestamps
    end
  end
end
