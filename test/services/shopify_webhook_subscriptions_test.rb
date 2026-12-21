require 'test_helper'
require 'webmock/minitest'

class ShopifyWebhookSubscriptionsTest < ActiveSupport::TestCase
  self.fixture_table_names = []
  URL = Shopify::WebhookSubscriptions::ENDPOINT

  setup do
    @env = ENV.to_h.slice('SHOPIFY_WEBHOOKS_ENABLED', 'SHOPIFY_WEBHOOK_SECRET', 'CHASE_ORDERS_TOKEN')
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
    ENV['SHOPIFY_WEBHOOK_SECRET'] = 'fake-webhook-secret'
    ENV['CHASE_ORDERS_TOKEN'] = 'fake-existing-token'
    @service = Shopify::WebhookSubscriptions.new
    @topics = ShopifyWebhookEvent::TOPICS
    @subscriptions = @topics.each_with_index.map { |topic, index| subscription(topic, index + 1) }
  end
  teardown do
    %w[SHOPIFY_WEBHOOKS_ENABLED SHOPIFY_WEBHOOK_SECRET CHASE_ORDERS_TOKEN].each { |key| ENV[key] = @env[key] }
  end

  test 'dry run paginates all subscriptions with the existing token and never mutates' do
    listing = operation('HoneyWebhookSubscriptions').with do |request|
      request.headers['X-Shopify-Access-Token'] == 'fake-existing-token'
    end.to_return(response(page(@subscriptions.first(2), next_cursor: 'page-2')), response(page(@subscriptions.drop(2))))
    result = @service.call
    assert result[:dry_run]
    assert_equal @topics, result[:existing]
    assert_empty result[:missing]
    assert_empty result[:conflicts]
    assert_requested listing, times: 2
    assert_requested(:post, URL) { |request| JSON.parse(request.body).dig('variables', 'after') == 'page-2' }
    assert_no_mutations
    assert_not_includes result.to_json, 'https://'
  end

  test 'preview is permitted with receiver disabled and reports missing topics' do
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'false'
    ENV.delete('SHOPIFY_WEBHOOK_SECRET')
    operation('HoneyWebhookSubscriptions').to_return(response(page(@subscriptions.first(1))))
    result = @service.call
    assert_equal @topics.drop(1), result[:missing]
    assert_empty result[:created]
    assert_no_mutations
  end

  test 'apply requires receiver enabled and secret before any API access' do
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'false'
    assert_raises(Shopify::WebhookSubscriptions::Error) { @service.call(apply: true) }
    ENV['SHOPIFY_WEBHOOKS_ENABLED'] = 'true'
    ENV['SHOPIFY_WEBHOOK_SECRET'] = ' '
    assert_raises(Shopify::WebhookSubscriptions::Error) { @service.call(apply: true) }
    assert_not_requested :post, URL
  end

  test 'missing token fails before API access' do
    ENV.delete('CHASE_ORDERS_TOKEN')
    assert_raises(Shopify::WebhookSubscriptions::Error) { @service.call }
    assert_not_requested :post, URL
  end

  test 'apply creates only missing topics and reads each new subscription back' do
    operation('HoneyWebhookSubscriptions').to_return(response(page(@subscriptions.drop(2))))
    created = operation('HoneyWebhookSubscriptionCreate').to_return do |request|
      variables = JSON.parse(request.body)['variables']
      assert_equal({ 'uri' => Shopify::WebhookSubscriptions::CALLBACK, 'format' => 'JSON' }, variables['input'])
      index = @topics.index { |topic| topic.tr('/', '_').upcase == variables['topic'] }
      assert_includes [0, 1], index
      response('webhookSubscriptionCreate' => { 'webhookSubscription' => { 'id' => @subscriptions[index]['id'] }, 'userErrors' => [] })
    end
    read = operation('HoneyWebhookSubscriptionRead').to_return do |request|
      id = JSON.parse(request.body).dig('variables', 'id')
      response('webhookSubscription' => @subscriptions.find { |row| row['id'] == id })
    end
    result = @service.call(apply: true)
    assert_equal @topics.first(2), result[:created]
    assert_empty result[:missing]
    assert_equal @topics.drop(2), result[:existing]
    assert_requested created, times: 2
    assert_requested read, times: 2
  end

  test 'already configured subscriptions do not create duplicates on repeated apply' do
    operation('HoneyWebhookSubscriptions').to_return(response(page(@subscriptions)))
    2.times do
      result = @service.call(apply: true)
      assert_empty result[:created]
      assert_equal @topics, result[:existing]
    end
    assert_no_mutations
  end

  test 'different callback filtered payload and non JSON formats block all creates without exposing their values' do
    [
      { 'uri' => 'https://private.example.test/callback?secret=do-not-log' },
      { 'filter' => 'status:open' },
      { 'includeFields' => ['id'] },
      { 'format' => 'XML' }
    ].each do |override|
      operation('HoneyWebhookSubscriptions').to_return(response(page([@subscriptions.first.merge(override)])))
      result = @service.call(apply: true)
      assert result[:blocked]
      assert_equal [@topics.first], result[:conflicts]
      assert_empty result[:created]
      assert_not_includes result.to_json, 'do-not-log'
      assert_not_includes result.to_json, 'https://'
    end
    assert_no_mutations
  end

  test 'a conflict is reported even when the same topic also has a compatible subscription' do
    rows = [@subscriptions.first, @subscriptions.first.merge('id' => 'gid://shopify/WebhookSubscription/100', 'uri' => 'https://other.example.test')]
    operation('HoneyWebhookSubscriptions').to_return(response(page(rows)))
    assert_equal [@topics.first], @service.call[:conflicts]
    assert_no_mutations
  end

  test 'incomplete list and repeated cursors fail closed before mutation' do
    operation('HoneyWebhookSubscriptions').to_return(response(page([], next_cursor: 'same-page')))
    assert_raises(Shopify::WebhookSubscriptions::Error) { @service.call(apply: true) }
    operation('HoneyWebhookSubscriptions').to_return(response('webhookSubscriptions' => { 'nodes' => nil }))
    assert_raises(Shopify::WebhookSubscriptions::Error) { @service.call(apply: true) }
    assert_no_mutations
  end

  test 'creation user errors are sanitized and stop subsequent creates' do
    operation('HoneyWebhookSubscriptions').to_return(response(page([])))
    create = operation('HoneyWebhookSubscriptionCreate').to_return(response('webhookSubscriptionCreate' => {
      'webhookSubscription' => nil, 'userErrors' => [{ 'field' => ['uri'], 'message' => 'https://private.test/?secret=do-not-log' }]
    }))
    error = assert_raises(Shopify::WebhookSubscriptions::Error) { @service.call(apply: true) }
    assert_not_includes error.message, 'do-not-log'
    assert_not_includes error.message, 'https://'
    assert_requested create, times: 1
    assert_not_requested(:post, URL) { |request| JSON.parse(request.body)['query'].include?('HoneyWebhookSubscriptionRead') }
  end

  test 'creation is not successful unless a separate read matches the intended callback and payload' do
    operation('HoneyWebhookSubscriptions').to_return(response(page(@subscriptions.drop(1))))
    operation('HoneyWebhookSubscriptionCreate').to_return(response('webhookSubscriptionCreate' => {
      'webhookSubscription' => { 'id' => @subscriptions.first['id'] }, 'userErrors' => []
    }))
    operation('HoneyWebhookSubscriptionRead').to_return(response('webhookSubscription' => @subscriptions.first.merge('format' => 'XML')))
    assert_raises(Shopify::WebhookSubscriptions::Error) { @service.call(apply: true) }
  end

  test 'HTTP GraphQL malformed JSON and network errors remain sanitized' do
    [
      { status: 403, body: 'do-not-log' },
      { status: 200, body: { errors: [{ message: 'do-not-log' }] }.to_json, headers: { 'Content-Type' => 'application/json' } },
      { status: 200, body: 'not-json', headers: { 'Content-Type' => 'application/json' } }
    ].each do |reply|
      operation('HoneyWebhookSubscriptions').to_return(reply)
      error = assert_raises(Shopify::WebhookSubscriptions::Error) { @service.call }
      assert_not_includes error.message, 'do-not-log'
    end
    operation('HoneyWebhookSubscriptions').to_timeout
    assert_raises(Shopify::WebhookSubscriptions::Error) { @service.call }
    assert_no_mutations
  end

  private

  def operation(name)
    stub_request(:post, URL).with { |request| JSON.parse(request.body)['query'].match?(/\b#{name}\b/) }
  end

  def subscription(topic, id)
    { 'id' => "gid://shopify/WebhookSubscription/#{id}", 'topic' => topic.tr('/', '_').upcase,
      'uri' => Shopify::WebhookSubscriptions::CALLBACK, 'format' => 'JSON', 'filter' => nil, 'includeFields' => [] }
  end

  def page(nodes, next_cursor: nil)
    { 'webhookSubscriptions' => { 'nodes' => nodes, 'pageInfo' => { 'hasNextPage' => next_cursor.present?, 'endCursor' => next_cursor } } }
  end

  def response(data)
    { status: 200, body: { data: data }.to_json, headers: { 'Content-Type' => 'application/json' } }
  end

  def assert_no_mutations
    assert_not_requested(:post, URL) { |request| JSON.parse(request.body)['query'].include?('mutation ') }
  end
end
