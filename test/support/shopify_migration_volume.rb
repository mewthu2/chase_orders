# frozen_string_literal: true

# This script only runs on the empty disposable database bootstrapped from
# the PR base. Model callbacks would use columns that do not yet exist.
abort 'Not an isolated CI database' unless Rails.env.test? && ENV['GITHUB_ACTIONS'] == 'true' &&
  ENV['CHASE_ORDERS_TOKEN'] == 'ci-fake-token' &&
  ActiveRecord::Base.connection_db_config.database == 'honey_shopify_webhooks_ci' &&
  ActiveRecord::Base.connection_db_config.host == '127.0.0.1'

sizes = { customers: 35_000, products: 5_000, orders: 65_000, order_items: 210_000 }
models = sizes.keys.to_h do |name|
  model = Object.const_set("Synthetic#{name.to_s.classify}", Class.new(ActiveRecord::Base))
  model.table_name = name.to_s
  [name, model]
end
case ARGV.first
when 'prepare'
  abort 'Expected empty business tables' if models.values.any?(&:exists?)
  now = Time.current
  sizes.each do |name, size|
    (1..size).each_slice(1_000) do |ids|
      rows = ids.map do |id|
        attrs = case name
        when :customers then { shopify_customer_id: "ci-#{id}", tags: 'synthetic-tag,' * 12 }
        when :products then { sku: "CI-#{id}" }
        when :orders
          { shopify_order_id: "ci-#{id}", customer_id: 1 + id % sizes[:customers], current_total_price: 100,
            note_attributes: [{ name: 'ci', value: 'synthetic' * 80 }], tiny_order_id: id }
        when :order_items
          { order_id: 1 + id % sizes[:orders], product_id: 1 + id % sizes[:products],
            sku: "CI-#{1 + id % sizes[:products]}", quantity: 1, price: '100.00' }
        end
        attrs.merge(id: id, created_at: now, updated_at: now)
      end
      models.fetch(name).insert_all!(rows)
    end
  end
  puts "Migration volume: #{sizes.inspect}"
when 'verify'
  sizes.each do |name, size|
    abort "Changed count for #{name}" unless models.fetch(name).count == size
  end
  abort 'Changed customer tags' unless models[:customers].where(tags: 'synthetic-tag,' * 12).count == sizes[:customers]
  abort 'Changed order totals' unless models[:orders].sum(:current_total_price) == 100 * sizes[:orders]
  abort 'Changed item totals' unless models[:order_items].sum(:quantity) == sizes[:order_items]
  # Remove just the numbered fixtures, in foreign-key order, before Rails tests.
  sizes.reverse_each { |name, size| models.fetch(name).where(id: 1..size).delete_all }
  puts 'Migration volume: preserved row counts, tags, sales and units through rollback and reapply'
else
  abort 'Expected prepare or verify'
end
