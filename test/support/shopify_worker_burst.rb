# Run only against the disposable CI services. Never use a store token here.
abort 'Not an isolated CI database' unless Rails.env.test? && ENV['GITHUB_ACTIONS'] == 'true' &&
  ActiveRecord::Base.connection_db_config.database == 'honey_shopify_webhooks_ci' &&
  ENV['REDIS_URL'] == 'redis://127.0.0.1:6379/9' && ENV['CHASE_ORDERS_TOKEN'] == 'ci-fake-token'

ShopifyWebhookJob.queue_adapter = :sidekiq
prefix = "ci-burst-#{SecureRandom.hex(6)}"
stamp = '2026-12-21T01:00:00Z'
products = 3.times.map { |n| Product.create!(sku: "#{prefix}-#{n}") }
ids = (980_000_001..980_000_100).map(&:to_s)
events = []
start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
ids.each_with_index do |id, i|
  items = products.each_with_index.map do |product, n|
    { 'sku' => product.sku, 'id' => i * 10 + n + 1, 'price' => '20.00', 'quantity' => 1, 'current_quantity' => 1 }
  end
  sale = { 'id' => id, 'created_at' => stamp, 'updated_at' => stamp, 'financial_status' => 'paid',
           'customer' => { 'id' => 990_000_001 + (i % 25), 'first_name' => 'Synthetic', 'updated_at' => stamp },
           'line_items' => items, 'current_total_price' => '60.00' }
  old = sale.merge('financial_status' => 'pending', 'current_total_price' => '0.00')
  versions = [['orders/paid', sale], ['orders/create', old]]
  versions.reverse! if i.odd?
  versions.each do |topic, payload|
    delivery = { delivery_id: "#{prefix}-#{id}-#{topic.tr('/', '-')}", topic: topic, payload: payload }
    receipt = ShopifyWebhookEvent.capture!(**delivery)
    events << receipt.id
    abort 'Duplicate receipt' unless receipt.id == ShopifyWebhookEvent.capture!(**delivery).id
  end
end
batch = ShopifyWebhookEvent.where(id: events)
deadline = start + 120
# The worker is a separate process. Never reuse a cached "still pending" reply.
ActiveRecord::Base.uncached do
  while batch.where(processed_at: nil).exists?
    if batch.where.not(error_code: nil).exists? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      warn "Burst event diagnostics #{batch.group(:topic, :attempts, :error_code).count.inspect}"
      abort 'Burst failed or timed out'
    end
    sleep 0.2
  end
end
elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
orders = Order.where(shopify_order_id: ids)
abort 'Unexpected receipt state' unless batch.count == 200 && batch.where(attempts: 1, payload: nil).count == 200
abort 'Incorrect sales' unless orders.count == 100 && orders.distinct.count(:shopify_order_id) == 100 &&
  orders.where(shopify_financial_status: 'paid').count == 100 && orders.sum(:current_total_price) == 6_000 &&
  orders.distinct.count(:customer_id) == 25 && orders.where(customer_id: nil).none?
abort 'Incorrect items' unless OrderItem.where(order_id: orders.select(:id)).sum(:quantity) == 300
puts format('Shopify burst: 400 submissions, 200 unique events, 100 paid orders, 300 units, 25 customers, %.3fs', elapsed)
