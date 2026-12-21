class AddShopifyWebhookImport < ActiveRecord::Migration[8.1]
  def change
    create_table :shopify_webhook_events do |t|
      t.string :delivery_id, null: false, collation: 'utf8mb4_bin'
      t.string :topic, null: false, limit: 64
      t.text :payload, size: :long
      t.integer :attempts, default: 0, null: false
      t.datetime :next_attempt_at, null: false
      t.datetime :processed_at
      t.datetime :failed_at
      t.string :error_code
      t.timestamps
      t.index :delivery_id, unique: true
      t.index %i[processed_at failed_at next_attempt_at], name: 'idx_shopify_events_due'
    end

    # The legacy orders table can contain duplicate IDs. A separate unique key
    # serializes both import paths without deleting or merging historical rows.
    create_table :shopify_import_locks do |t|
      t.string :resource_key, limit: 64, null: false, index: { unique: true }
    end

    add_column :orders, :shopify_updated_at, :datetime
    add_column :orders, :shopify_financial_status, :string
    add_column :orders, :shopify_fulfillment_status, :string
    add_column :orders, :shopify_cancelled_at, :datetime
    add_column :orders, :shopify_tracking, :json
    add_column :orders, :shopify_refunded_amount, :decimal, precision: 12, scale: 2
    add_index :orders, :shopify_order_id
    add_column :order_items, :shopify_line_item_id, :string
    add_index :order_items, %i[order_id shopify_line_item_id], name: 'idx_order_items_shopify_line'
  end
end
