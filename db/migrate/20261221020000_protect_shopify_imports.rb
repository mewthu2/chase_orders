class ProtectShopifyImports < ActiveRecord::Migration[8.1]
  def change
    add_column :orders, :reconciled_into_order_id, :bigint
    add_column :orders, :shopify_customer_repair_pending, :boolean, null: false, default: false
    add_column :order_items, :tiny_original_quantity, :integer
    add_column :order_items, :shopify_original_quantity, :integer
    add_column :shopify_import_locks, :next_request_at, :datetime, precision: 6
    add_index :orders, %i[kinds tiny_order_id], name: 'idx_orders_tiny_source'
    add_index :products, :sku
    create_table :shopify_reconciliation_cursors do |t|
      t.string :resource, null: false
      t.datetime :completed_at
      t.datetime :window_end
      t.text :page_info
      t.string :lease_token
      t.datetime :lease_until
      t.timestamps
      t.index :resource, unique: true
    end
    # On rollback, reject an unsafe narrowing before dropping any other columns.
    reversible do |direction|
      direction.up { change_column :customers, :tags, :text }
      direction.down do
        if connection.select_value("SELECT 1 FROM customers WHERE CHAR_LENGTH(tags) > 255 LIMIT 1")
          raise ActiveRecord::IrreversibleMigration, 'Preserve as tags longas antes de reduzir a coluna.'
        end
        change_column :customers, :tags, :string
      end
    end
  end
end
