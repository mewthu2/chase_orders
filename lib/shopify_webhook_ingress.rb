require 'base64'
require 'json'
require 'openssl'
require 'active_support/security_utils'

# Terminal Rack endpoint: Shopify bodies never reach Rails' parameter parsers,
# request logger or exception pages. Install after Executor and before
# Rack::MethodOverride, which can parse POST bodies before a controller runs.
class ShopifyWebhookIngress
  PATH = '/webhooks/shopify'.freeze
  SHOP_DOMAIN = 'chasebrasil.myshopify.com'.freeze
  MAX_BYTES = 5 * 1024 * 1024
  DELIVERY_ID = /\A[A-Za-z0-9][A-Za-z0-9_.-]{0,254}\z/
  POSITIVE_ID = /\A[1-9][0-9]*\z/
  OBJECT_FIELDS = %w[customer shipping_address billing_address default_address].freeze
  OBJECT_ARRAY_FIELDS = %w[line_items refund_line_items transactions addresses].freeze

  def initialize(app)
    @app = app
  end

  def call(env)
    return @app.call(env) unless env['PATH_INFO'] == PATH
    receive_request(env)
  end

  private

  def receive_request(env)
    return reply(405, 'method_not_allowed', 'allow' => 'POST') unless env['REQUEST_METHOD'] == 'POST'

    secret = ENV['SHOPIFY_WEBHOOK_SECRET']
    return unavailable unless ENV['SHOPIFY_WEBHOOKS_ENABLED'] == 'true' && secret && !secret.strip.empty?

    # SQL diagnostics can include bind values. Silence the request-scoped
    # application/database loggers as well as bypassing controller logging.
    ShopifyWebhookEvent.without_payload_logs { receive(env, secret) }
  rescue StandardError
    # Do not expose parser errors, SQL bind values, credentials or payloads.
    # Shopify retries non-2xx responses; capture! owns durable idempotency.
    unavailable
  end

  def receive(env, secret)
    return reply(401, 'unauthorized') unless env['HTTP_X_SHOPIFY_SHOP_DOMAIN'] == SHOP_DOMAIN
    return reply(415, 'unsupported_media_type') unless env['CONTENT_TYPE'].to_s.split(';', 2).first.to_s.strip.downcase == 'application/json'
    return reply(415, 'unsupported_content_encoding') unless ['', 'identity'].include?(env['HTTP_CONTENT_ENCODING'].to_s)

    delivery_id = env['HTTP_X_SHOPIFY_WEBHOOK_ID'].to_s
    return reply(400, 'invalid_delivery_id') unless DELIVERY_ID.match?(delivery_id)

    topic = env['HTTP_X_SHOPIFY_TOPIC'].to_s
    return reply(422, 'unsupported_topic') unless ShopifyWebhookEvent::TOPICS.include?(topic)

    length = env['CONTENT_LENGTH'].to_s
    return reply(400, 'invalid_content_length') unless length.empty? || /\A[0-9]+\z/.match?(length)
    return reply(413, 'payload_too_large') if length.to_i > MAX_BYTES

    bytes = read_body(env['rack.input'])
    return reply(413, 'payload_too_large') if bytes.bytesize > MAX_BYTES
    return reply(401, 'unauthorized') unless authentic?(bytes, env['HTTP_X_SHOPIFY_HMAC_SHA256'], secret)

    begin
      text = bytes.dup.force_encoding(Encoding::UTF_8)
      return reply(400, 'invalid_json') unless text.valid_encoding?
      payload = JSON.parse(text)
    rescue JSON::ParserError, EncodingError
      return reply(400, 'invalid_json')
    end
    return reply(422, 'invalid_payload') unless valid_payload?(topic, payload)

    ShopifyWebhookEvent.capture!(delivery_id: delivery_id, topic: topic, payload: payload)
    reply(200, 'accepted')
  end

  def read_body(input)
    bytes = +''.b
    while bytes.bytesize <= MAX_BYTES
      chunk = input.read([64 * 1024, MAX_BYTES + 1 - bytes.bytesize].min)
      break if chunk.nil? || chunk.empty?
      bytes << chunk.b
    end
    bytes
  end

  def authentic?(bytes, header, secret)
    return false unless header.is_a?(String) && header.bytesize == 44
    supplied = Base64.strict_decode64(header)
    return false unless supplied.bytesize == 32

    previous = ENV['SHOPIFY_WEBHOOK_SECRET_PREVIOUS']
    secrets = [secret, previous].compact.reject { |value| value.strip.empty? }.uniq
    # Evaluate each configured key even if the current one matches.
    secrets.map do |key|
      expected = OpenSSL::HMAC.digest('SHA256', key, bytes)
      ActiveSupport::SecurityUtils.fixed_length_secure_compare(expected, supplied)
    end.any?
  rescue ArgumentError
    false
  end

  def valid_payload?(topic, payload)
    return false unless payload.is_a?(Hash) && positive_id?(payload['id'])
    if topic.start_with?('refunds/', 'fulfillments/')
      return false unless positive_id?(payload['order_id'])
    end
    return false unless OBJECT_FIELDS.all? { |field| payload[field].nil? || payload[field].is_a?(Hash) }
    OBJECT_ARRAY_FIELDS.all? do |field|
      !payload.key?(field) || (payload[field].is_a?(Array) && payload[field].all? { |item| item.is_a?(Hash) })
    end
  end

  def positive_id?(value)
    (value.is_a?(Integer) || value.is_a?(String)) && POSITIVE_ID.match?(value.to_s)
  end

  def unavailable
    reply(503, 'temporarily_unavailable', 'retry-after' => '60')
  end

  def reply(status, result, headers = {})
    [status, { 'content-type' => 'application/json', 'cache-control' => 'no-store' }.merge(headers), [JSON.generate(result: result)]]
  end
end
