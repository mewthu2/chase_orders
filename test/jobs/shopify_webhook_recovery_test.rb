# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'timeout'

class ShopifyWebhookRecoveryTest < ActiveJob::TestCase
  self.fixture_table_names = []
  # Two connections must see the same committed receipts.
  self.use_transactional_tests = false

  setup do
    @enabled = ENV['SHOPIFY_WEBHOOKS_ENABLED']
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
    @prefix = "recovery-#{SecureRandom.uuid}-"
    @receipts = ShopifyWebhookEvent.where('delivery_id LIKE ?', "#{@prefix}%")
  end

  teardown do
    @receipts.delete_all
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = @enabled
  end

  test 'two overlapping dispatchers and three more batches cover 1000 stalled receipts exactly once' do
    ids = seed_receipts(1_000)
    sent = Queue.new
    waiting = Queue.new
    resume = Queue.new
    # Simulate a stalled Redis call after the first database reservation.
    publish = lambda do |id|
      if id == ids.first
        waiting << true
        resume.pop
      end
      sent << id
      true
    end

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ShopifyWebhookEvent.stub(:enqueue, publish) do
      first = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { recover_batch }
      end
      begin
        Timeout.timeout(20) do
          waiting.pop
          assert_equal 200, recover_batch
          resume << true
          assert_equal 200, first.value
        end
      ensure
        resume << true
        first.join(5) || first.kill.join
      end
      3.times { assert_equal 200, recover_batch }
      assert_equal 0, recover_batch
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    puts format('Shopify recovery: 1000 synthetic IDs, five MySQL batches, stubbed dispatch, %.3fs', elapsed)
    assert_equal 1_000, sent.size
    assert_equal ids, Array.new(sent.size) { sent.pop }.sort
    assert_equal [0], @receipts.distinct.pluck(:attempts)
  end

  test 'pause, lost notification and crashed worker preserve the attempt budget' do
    event = ShopifyWebhookEvent.find(seed_receipts(1).first)
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'false'
    assert_equal 0, recover_batch
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
    notifications = []
    ShopifyWebhookJob.stub(:perform_later, ->(id) { notifications << id }) do
      assert_equal 1, recover_batch
      assert_equal [event.id], notifications
    end
    assert_equal 0, recover_batch

    travel 3.minutes do
      assert_equal 1, recover_batch
      assert_equal 1, event.claim!
      assert_nil event.claim!
      assert_equal 0, recover_batch
    end
    travel 11.minutes do
      assert_equal 1, recover_batch
      assert_equal 2, event.claim!
      event.complete!(1)
      assert_nil event.reload.processed_at
      event.complete!(2)
      assert event.reload.processed_at
      assert_nil event.payload
    end
  end

  test 'partial outage immediately frees unsent IDs but never revokes a concurrent worker lease' do
    ids = seed_receipts(4)
    calls = []
    publish = lambda do |id|
      calls << id
      next true if id == ids.first

      # Another notification reached a worker while the dispatcher was waiting.
      ShopifyWebhookEvent.find(ids.last).claim!
      false
    end
    ShopifyWebhookEvent.stub(:enqueue, publish) { assert_equal 1, recover_batch }
    assert_equal ids.first(2), calls
    assert_nil ShopifyWebhookEvent.find(ids.last).claim!
    recovered = []
    ShopifyWebhookEvent.stub(:enqueue, ->(id) { recovered << id }) do
      assert_equal 2, recover_batch
      assert_equal 0, recover_batch
    end
    assert_equal ids[1, 2], recovered
  end

  private

  def seed_receipts(count)
    overdue = 10.minutes.ago
    rows = Array.new(count) do |n|
      { delivery_id: "#{@prefix}#{n}", topic: 'customers/update',
        payload: { id: n + 1 }.to_json, next_attempt_at: overdue }
    end
    ShopifyWebhookEvent.insert_all!(rows)
    @receipts.order(:id).pluck(:id)
  end

  def recover_batch
    @receipts.scoping { ShopifyWebhookEvent.recover! }
  end
end
