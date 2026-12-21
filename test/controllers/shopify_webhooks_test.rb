require 'test_helper'
require 'minitest/mock'
require 'stringio'
require 'base64'
require 'openssl'

class ShopifyWebhooksTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  self.fixture_table_names = []

  ENV_KEYS = %w[SHOPIFY_WEBHOOKS_ENABLED SHOPIFY_WEBHOOK_SECRET SHOPIFY_WEBHOOK_SECRET_PREVIOUS].freeze
  SECRET = 'test-only-shopify-webhook-secret'.freeze
  PREVIOUS_SECRET = 'test-only-previous-webhook-secret'.freeze

  setup do
    @saved_env = ENV_KEYS.to_h { |key| [key, ENV[key]] }
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
    ENV['SHOPIFY_WEBHOOK_SECRET'] = SECRET
    ENV.delete('SHOPIFY_WEBHOOK_SECRET_PREVIOUS')
  end

  teardown do
    @saved_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  def signature(bytes, secret = SECRET)
    Base64.strict_encode64(OpenSSL::HMAC.digest('SHA256', secret, bytes))
  end

  def webhook_headers(bytes, overrides = {})
    {
      'CONTENT_TYPE' => 'application/json',
      'X-Shopify-Hmac-Sha256' => signature(bytes),
      'X-Shopify-Shop-Domain' => 'chasebrasil.myshopify.com',
      'X-Shopify-Topic' => 'orders/updated',
      'X-Shopify-Webhook-Id' => 'test-delivery-001'
    }.merge(overrides)
  end

  def deliver(bytes = '{"id":123}', headers: {})
    post shopify_webhooks_path, params: bytes, headers: webhook_headers(bytes, headers)
  end

  def without_capture
    ShopifyWebhookEvent.stub(:capture!, ->(**) { flunk 'Rejected webhook must not persist or enqueue' }) { yield }
  end

  test 'helper points to the terminal Rack endpoint before Rails parameter parsing' do
    assert_equal '/webhooks/shopify', shopify_webhooks_path
    middleware = Rails.application.middleware.map(&:klass)
    ingress = middleware.index(ShopifyWebhookIngress)
    assert ingress, 'Shopify ingress must be installed'
    assert_operator middleware.index(ActionDispatch::Executor), :<, ingress
    assert_operator ingress, :<, middleware.index(Rack::MethodOverride)
    assert_operator ingress, :<, middleware.index(Rails::Rack::Logger)
  end

  test 'valid raw JSON is delivered without a browser login and preserves the original object' do
    bytes = "{\n  \"id\": 123, \"email\": \"client@example.test\", \"note\": \"Olá ☀\", \"line_items\": []\n}\n"
    captured = []
    ShopifyWebhookEvent.stub(:capture!, ->(**attributes) { captured << attributes; Object.new }) do
      deliver(bytes)
    end
    assert_response :ok
    assert_equal 'no-store', response.headers['Cache-Control']
    assert_equal 'accepted', response.parsed_body['result']
    assert_equal [{ delivery_id: 'test-delivery-001', topic: 'orders/updated', payload: JSON.parse(bytes) }], captured
  end

  test 'repeated authenticated deliveries acknowledge the durable event without duplicating it' do
    delivery_id = "integration-delivery-#{SecureRandom.hex(8)}"
    with_test_adapter do
      assert_difference -> { ShopifyWebhookEvent.where(delivery_id: delivery_id).count }, 1 do
        2.times do
          deliver('{"id":123,"line_items":[]}', headers: { 'X-Shopify-Webhook-Id' => delivery_id })
          assert_response :ok
        end
      end
    end
    assert_equal 'orders/updated', ShopifyWebhookEvent.find_by!(delivery_id: delivery_id).topic
  end

  test 'feature is disabled unless explicitly true and a dedicated current secret exists' do
    without_capture do
      [nil, '', 'false', 'TRUE', '1'].each do |flag|
        flag.nil? ? ENV.delete('SHOPIFY_WEBHOOKS_ENABLED') : ENV['SHOPIFY_WEBHOOKS_ENABLED'] = flag
        deliver
        assert_response :service_unavailable
      end
      ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
      ENV['SHOPIFY_WEBHOOK_SECRET_PREVIOUS'] = PREVIOUS_SECRET
      [nil, '', '   '].each do |secret|
        secret.nil? ? ENV.delete('SHOPIFY_WEBHOOK_SECRET') : ENV['SHOPIFY_WEBHOOK_SECRET'] = secret
        deliver
        assert_response :service_unavailable
      end
    end
  end

  test 'previous secret supports rotation only when the current secret remains configured' do
    ENV['SHOPIFY_WEBHOOK_SECRET_PREVIOUS'] = PREVIOUS_SECRET
    bytes = '{"id":123}'
    ShopifyWebhookEvent.stub(:capture!, ->(**) { Object.new }) do
      [SECRET, PREVIOUS_SECRET].each do |secret|
        deliver(bytes, headers: { 'X-Shopify-Hmac-Sha256' => signature(bytes, secret) })
        assert_response :ok
      end
    end
    without_capture do
      deliver(bytes, headers: { 'X-Shopify-Hmac-Sha256' => signature(bytes, 'unrelated-admin-token') })
      assert_response :unauthorized
    end
  end

  test 'missing malformed and changed-body signatures are rejected before persistence' do
    bytes = '{ "id": 123 }'
    without_capture do
      ['', 'not-base64', '!' * 44, Base64.strict_encode64('short'), signature('{"id":123}')].each do |hmac|
        deliver(bytes, headers: { 'X-Shopify-Hmac-Sha256' => hmac })
        assert_response :unauthorized
      end
    end
  end

  test 'shop domain must match exactly without suffixes ports or alternate hosts' do
    without_capture do
      ['', 'chasebrasil.com', 'other.myshopify.com', 'chasebrasil.myshopify.com.evil.test',
       'chasebrasil.myshopify.com:443', 'CHASEBRASIL.myshopify.com'].each do |shop|
        deliver(headers: { 'X-Shopify-Shop-Domain' => shop })
        assert_response :unauthorized
      end
    end
  end

  test 'delivery id is required bounded and safe ASCII without requiring a UUID' do
    without_capture do
      ['', 'a' * 256, 'delivery with spaces', '../delivery', 'entrega-ç'].each do |delivery_id|
        deliver(headers: { 'X-Shopify-Webhook-Id' => delivery_id })
        assert_response :bad_request
      end
    end
    ShopifyWebhookEvent.stub(:capture!, ->(**) { Object.new }) do
      deliver(headers: { 'X-Shopify-Webhook-Id' => 'delivery_123.replay-1' })
      assert_response :ok
    end
  end

  test 'every configured topic is accepted and unsupported topics are rejected' do
    ShopifyWebhookEvent.stub(:capture!, ->(**) { Object.new }) do
      ShopifyWebhookEvent::TOPICS.each do |topic|
        deliver('{"id":123,"order_id":456}', headers: { 'X-Shopify-Topic' => topic })
        assert_response :ok
      end
    end
    without_capture do
      ['', 'orders/delete', 'products/update', 'ORDERS/UPDATED', 'orders/updated '].each do |topic|
        deliver(headers: { 'X-Shopify-Topic' => topic })
        assert_response 422
      end
    end
  end

  test 'invalid JSON and invalid entity shapes never reach capture' do
    without_capture do
      ['', '{', '{"id":123,', "{\"id\":123,\"note\":\"\xFF\"}".b].each do |bytes|
        deliver(bytes)
        assert_response :bad_request
      end
      ['null', '[]', '123', '"text"', '{}', '{"id":0}', '{"id":-1}', '{"id":1.5}',
       '{"id":"1e3"}', '{"id":true}', '{"id":[]}', '{"id":""}', '{"id":"-3"}',
       '{"id":123,"line_items":{}}', '{"id":123,"line_items":["invalid"]}',
       '{"id":123,"customer":[]}', '{"id":123,"shipping_address":"invalid"}'].each do |bytes|
        deliver(bytes)
        assert_response 422
      end
    end
  end

  test 'refund and fulfillment callbacks require a positive parent order identifier' do
    without_capture do
      %w[refunds/create fulfillments/create fulfillments/update].each do |topic|
        [nil, 0, -1, 1.5, '', 'NaN', {}, []].each do |order_id|
          deliver({ id: 123, order_id: order_id }.to_json, headers: { 'X-Shopify-Topic' => topic })
          assert_response 422
        end
      end
    end
    ShopifyWebhookEvent.stub(:capture!, ->(**) { Object.new }) do
      deliver('{"id":"123","order_id":"456"}', headers: { 'X-Shopify-Topic' => 'refunds/create' })
      assert_response :ok
    end
  end

  test 'wrong method and content type are rejected without changing global CSRF behavior' do
    without_capture do
      get shopify_webhooks_path
      assert_response :method_not_allowed
      assert_equal 'POST', response.headers['Allow']
      %w[text/plain application/x-www-form-urlencoded multipart/form-data].each do |type|
        deliver(headers: { 'CONTENT_TYPE' => type })
        assert_response :unsupported_media_type
      end
      deliver(headers: { 'Content-Encoding' => 'gzip' })
      assert_response :unsupported_media_type
    end
    existing_protection = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    ShopifyWebhookEvent.stub(:capture!, ->(**) { Object.new }) do
      deliver
      assert_response :ok
    end
    assert ActionController::Base.allow_forgery_protection
  ensure
    ActionController::Base.allow_forgery_protection = existing_protection unless existing_protection.nil?
  end

  test 'declared oversize bodies are rejected before reading or parsing' do
    without_capture do
      env = Rack::MockRequest.env_for(shopify_webhooks_path, method: 'POST', input: '')
      env.merge!(rack_headers('{"id":123}'))
      env['CONTENT_LENGTH'] = (ShopifyWebhookIngress::MAX_BYTES + 1).to_s
      env['rack.input'] = Object.new # read would fail if called
      status, _, body = Rails.application.call(env)
      assert_equal 413, status
      body.close if body.respond_to?(:close)
    end
  end

  test 'chunked and falsely small declared payloads stop after at most five megabytes plus one byte' do
    without_capture do
      [nil, '1'].each do |declared_length|
        stream = BoundedTestStream.new(ShopifyWebhookIngress::MAX_BYTES + 10_000)
        env = Rack::MockRequest.env_for(shopify_webhooks_path, method: 'POST', input: '')
        env.merge!(rack_headers('{"id":123}'))
        env['rack.input'] = stream
        declared_length ? env['CONTENT_LENGTH'] = declared_length : env.delete('CONTENT_LENGTH')
        env['HTTP_TRANSFER_ENCODING'] = 'chunked'
        status, _, body = Rails.application.call(env)
        assert_equal 413, status
        assert_equal ShopifyWebhookIngress::MAX_BYTES + 1, stream.bytes_read
        body.close if body.respond_to?(:close)
      end
    end
  end

  test 'database failures are retriable and neither payload nor exception text is logged or returned' do
    marker = 'private-customer-marker@example.test'
    sink = StringIO.new
    logger = ActiveSupport::Logger.new(sink)
    old_rails_logger, old_db_logger = Rails.logger, ActiveRecord::Base.logger
    Rails.logger = ActiveRecord::Base.logger = logger
    ShopifyWebhookEvent.stub(:capture!, ->(**) {
      ActiveRecord::Base.logger.debug("INSERT payload #{marker}")
      raise ActiveRecord::StatementInvalid, "private SQL #{marker} #{SECRET}"
    }) do
      deliver({ id: 123, email: marker }.to_json)
      assert_response :service_unavailable
      assert_equal '60', response.headers['Retry-After']
      assert_not_includes response.body, marker
      assert_not_includes response.body, SECRET
    end
    deliver("{\"id\":123,\"email\":\"#{marker}\",")
    assert_response :bad_request
    assert_not_includes sink.string, marker
    assert_not_includes sink.string, SECRET
  ensure
    Rails.logger, ActiveRecord::Base.logger = old_rails_logger, old_db_logger
  end

  test 'non-webhook requests and exceptions remain owned by the original application' do
    env = { 'PATH_INFO' => '/orders', 'REQUEST_METHOD' => 'POST', 'rack.input' => Object.new }
    app = ShopifyWebhookIngress.new(->(passed) { assert_same env, passed; [204, {}, []] })
    assert_equal 204, app.call(env).first
    app = ShopifyWebhookIngress.new(->(_) { raise ArgumentError, 'original error' })
    assert_raises(ArgumentError) { app.call(env) }
  end

  private

  def rack_headers(bytes)
    webhook_headers(bytes).to_h do |key, value|
      [key == 'CONTENT_TYPE' ? key : "HTTP_#{key.upcase.tr('-', '_')}", value]
    end
  end

  def with_test_adapter
    old_adapter = ShopifyWebhookJob.queue_adapter
    ShopifyWebhookJob.queue_adapter = :test
    yield
  ensure
    ShopifyWebhookJob.queue_adapter = old_adapter
  end

  class BoundedTestStream
    attr_reader :bytes_read

    def initialize(size)
      @size = size
      @bytes_read = 0
    end

    def read(length)
      count = [length, @size - @bytes_read].min
      return nil if count.zero?
      @bytes_read += count
      'x' * count
    end
  end
end
