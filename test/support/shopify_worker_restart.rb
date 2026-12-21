# frozen_string_literal: true
require 'sidekiq/api'

abort 'Not an isolated CI database' unless Rails.env.test? && ENV['GITHUB_ACTIONS'] == 'true' &&
  ActiveRecord::Base.connection_db_config.database == 'honey_shopify_webhooks_ci' &&
  ENV['REDIS_URL'] == 'redis://127.0.0.1:6379/9' && ENV['CHASE_ORDERS_TOKEN'] == 'ci-fake-token'

# Simulate a broken Redis connection on receipt. Recover using two real
# dispatchers with Redis restored and the Sidekiq consumer still stopped.
class OfflineTestAdapter
  def enqueue(*) = raise(IOError, 'offline')
  def enqueue_at(*) = raise(IOError, 'offline')
end

queue = Sidekiq::Queue.new(ShopifyWebhookJob.queue_name)
receipts = ShopifyWebhookEvent.where('delivery_id LIKE ?', 'ci-restart-%')
case ARGV.first
when 'prepare'
  abort 'Expected an empty queue' if queue.size.positive? || receipts.exists?
  ShopifyWebhookJob.queue_adapter = OfflineTestAdapter.new
  ShopifyWebhookEvent.without_payload_logs do
    1_000.times do |i|
      ShopifyWebhookEvent.capture!(delivery_id: "ci-restart-#{i}", topic: 'customers/update',
        payload: { 'id' => 970_000_000 + (i % 100), 'first_name' => 'Synthetic', 'updated_at' => '2026-12-20T10:00:00Z' })
    end
  end
  abort 'Lost a receipt while offline' unless receipts.pending.count == 1_000 && queue.size.zero?
  receipts.update_all(next_attempt_at: 3.minutes.ago)
  ShopifyWebhookJob.queue_adapter = :sidekiq
  start = Queue.new
  threads = 2.times.map do
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        start.pop
        3.times.sum { ShopifyWebhookEvent.recover! }
      end
    end
  end
  threads.size.times { start << true }
  dispatched = threads.sum(&:value)
  abort 'Lost or repeated dispatch' unless dispatched == 1_000 && queue.size == 1_000 && ShopifyWebhookEvent.recover!.zero?
  puts 'Shopify restart: 1,000 durable receipts, 2 concurrent dispatchers, 1,000 jobs queued with consumer stopped'
when 'verify'
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 90
  ActiveRecord::Base.uncached do
    while receipts.pending.exists?
      abort 'Restart timed out' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.2
    end
  end
  abort 'Unexpected failures or double processing' unless queue.size.zero? &&
    receipts.where.not(processed_at: nil).where(payload: nil, attempts: 1, error_code: nil).count == 1_000
  abort 'Unexpected customer count' unless Customer.where(shopify_customer_id: (970_000_000..970_000_099).map(&:to_s)).count == 100
  puts 'Shopify restart: 1,000 receipts processed once, 100 customers, empty queue'
else
  abort 'Expected prepare or verify'
end
