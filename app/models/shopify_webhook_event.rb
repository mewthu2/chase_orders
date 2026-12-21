# frozen_string_literal: true

class ShopifyWebhookEvent < ApplicationRecord
  TOPICS = %w[
    orders/create orders/updated orders/paid orders/cancelled refunds/create
    fulfillments/create fulfillments/update customers/create customers/update
  ].freeze
  RETRY_DELAYS = [15.seconds, 1.minute, 5.minutes, 15.minutes, 1.hour].freeze
  LEASE = 5.minutes
  RECOVERY_GRACE = 2.minutes
  RECOVERY_BATCH = 200

  encrypts :payload
  scope :pending, -> { where(processed_at: nil, failed_at: nil) }

  def self.enabled? = ENV['SHOPIFY_WEBHOOKS_ENABLED'] == 'true'

  # The unique delivery ID is the receipt. Redis is only a notification
  # mechanism, so a lost enqueue can be repaired without a new HTTP delivery.
  def self.capture!(delivery_id:, topic:, payload:)
    event = find_or_create_by!(delivery_id: delivery_id) do |record|
      record.topic = topic
      record.payload = Shopify::WebhookPayload.reduce(topic, payload).to_json
      record.next_attempt_at = Time.current
    end
    enqueue(event.id) if event.previously_new_record?
    event
  end

  def self.enqueue(id, at: nil)
    job = at ? ShopifyWebhookJob.set(wait_until: at) : ShopifyWebhookJob
    !!job.perform_later(id)
  rescue StandardError => error
    Rails.logger.error "[ShopifyWebhook] enqueue event=#{id} error=#{error.class.name}"
    false
  end

  def self.recover!
    return 0 unless enabled?

    # Move each selected deadline to now. A worker can still claim it immediately,
    # but another dispatcher will not select it again during the grace period.
    # An expired reservation sorts behind the older, untouched backlog.
    now = Time.current
    cutoff = now - RECOVERY_GRACE
    ids = transaction do
      batch = pending.where(next_attempt_at: ..cutoff).order(:next_attempt_at, :id)
                     .limit(RECOVERY_BATCH).lock('FOR UPDATE SKIP LOCKED').pluck(:id)
      where(id: batch).update_all(next_attempt_at: now, updated_at: now) if batch.any?
      batch
    end

    # Do not hold MySQL locks during Redis I/O. On the first failure, return
    # unsent IDs to eligibility without touching a worker's lease or a retry.
    sent = ids.take_while { |id| enqueue(id) }.size
    if sent < ids.size
      pending.where(id: ids.drop(sent), next_attempt_at: now).update_all(next_attempt_at: cutoff)
    end
    sent
  end

  def self.recover_safely
    recover!
  rescue StandardError => error
    Rails.logger.error "[ShopifyWebhook] recovery error=#{error.class.name}"
  end

  # Claim in a short transaction. Never hold this lock during Shopify calls.
  # The attempt number fences a late worker after a crash or expired lease.
  def claim!
    with_lock do
      next if processed_at || failed_at || next_attempt_at > Time.current
      if attempts - throttle_deferrals > RETRY_DELAYS.length
        update!(failed_at: Time.current, error_code: 'WorkerLeaseExpired')
        next
      end

      update!(attempts: attempts + 1, next_attempt_at: LEASE.from_now)
      attempts
    end
  end

  def complete!(attempt)
    owned(attempt).update_all(processed_at: Time.current, payload: nil, error_code: nil, updated_at: Time.current)
  end

  def defer!(attempt, retry_at)
    # Keep increasing the ownership token, even on a throttled dispatch.
    updated = owned(attempt).update_all(throttle_deferrals: throttle_deferrals + 1,
      next_attempt_at: retry_at, error_code: 'ShopifyRateLimited', updated_at: Time.current)
    self.class.enqueue(id, at: retry_at) if updated == 1
  end

  def record_failure!(attempt, error)
    delay = RETRY_DELAYS[attempt - throttle_deferrals - 1]
    attributes = { error_code: error.class.name, updated_at: Time.current }
    retry_at = delay&.from_now
    retry_at = [retry_at, error.retry_at].max if delay && error.is_a?(Shopify::WebhookRest::Deferred)
    attributes.merge!(delay ? { next_attempt_at: retry_at } : { failed_at: Time.current })
    return if owned(attempt).update_all(attributes).zero?

    Rails.logger.warn "[ShopifyWebhook] event=#{id} topic=#{topic} attempt=#{attempt} error=#{error.class.name}"
    self.class.enqueue(id, at: attributes[:next_attempt_at]) if delay
  end

  def retry_failed!
    with_lock do
      raise ArgumentError, 'Somente falhas finais podem ser reabertas.' unless failed_at && !processed_at

      update!(attempts: 0, throttle_deferrals: 0, next_attempt_at: Time.current, failed_at: nil, error_code: nil)
    end
    self.class.enqueue(id)
  end

  # In debug mode SQL binds can contain customer and order attributes.
  def self.without_payload_logs(&block)
    [Rails.logger, ActiveRecord::Base.logger].compact.uniq.reverse_each do |logger|
      next unless logger.respond_to?(:silence)
      inner = block
      block = ->(*) { logger.silence(Logger::FATAL, &inner) }
    end
    block.call
  end

  private

  def owned(attempt)
    self.class.pending.where(id: id, attempts: attempt)
  end
end
