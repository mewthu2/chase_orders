# frozen_string_literal: true

require 'test_helper'
require 'webmock/minitest'

class WhatsappMartzClientTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  BASE = 'https://public.martzapis.com.br/v1'
  KEY = 'fictitious-test-key'
  SEARCH = { search: '5001' }.freeze
  BONUS = { customer_id: 123, used: false, expired: false }.freeze

  setup { @client = Whatsapp::MartzClient.new(api_key: KEY) }
  teardown { WebMock.reset! }

  test 'only configured clients can issue a request' do
    assert @client.configured?
    refute_includes @client.inspect, KEY
    [nil, '', '  '].each do |key|
      client = Whatsapp::MartzClient.new(api_key: key)
      refute client.configured?
      assert_state(:unconfigured) { client.list('orders', **SEARCH) }
    end
    assert_not_requested :any, /.*/
  end

  test 'unscoped searches, extra parameters and other paths never reach the network' do
    assert_state(:incomplete) { @client.list('orders') }
    assert_state(:incomplete) { @client.list('customers', search: ' ') }
    assert_state(:incomplete) { @client.list('orders', search: '5001', page: 2) }
    assert_state(:incomplete) { @client.list('orders', customer_id: '') }
    assert_state(:incomplete) { @client.list('orders', customer_id: 123, search: '5001') }
    assert_state(:incomplete) { @client.list('customers', customer_id: 123) }
    assert_state(:incomplete) { @client.list('bonus', **BONUS.merge(customer_id: nil)) }
    assert_state(:incomplete) { @client.list('bonus', **BONUS.merge(used: true)) }
    assert_state(:incomplete) { @client.list('bonus', **BONUS.merge(only_canceled: false)) }
    assert_state(:incomplete) { @client.list('../orders', **SEARCH) }
    assert_not_requested :any, /.*/
  end

  test 'orders can be scoped to a single Martz customer' do
    request = stub_list('orders', { customer_id: 'martz-42' }).to_return(body: payload([{ id: 42 }]))
    assert_equal [{ 'id' => 42 }], @client.list('orders', customer_id: 'martz-42')
    assert_requested request, times: 1
  end

  test 'customer searches encode the full email and return string keys' do
    filters = { search: 'ana+vip@example.test' }
    customer = { 'id' => 'c-42', 'email' => filters[:search] }
    request = stub_list('customers', filters).to_return(body: payload([customer]))

    assert_equal [customer], @client.list('customers', **filters)
    assert_requested request, times: 1
  end

  test 'bonus omits only_canceled and distinguishes an empty result' do
    request = stub_list('bonus', BONUS).to_return(body: payload([]))
    assert_equal [], @client.list('bonus', **BONUS)
    assert_requested request, times: 1
  end

  test 'all pages are requested with the original filters and returned in order' do
    first = stub_list.to_return(body: payload(rows, total: 21))
    last = stub_list(page: 2).to_return(body: payload([{ id: 21 }], total: 21, current_page: 2))

    assert_equal (1..21).to_a, @client.list('orders', **SEARCH).pluck('id')
    assert_requested first, times: 1
    assert_requested last, times: 1
  end

  test 'inconsistent metadata, malformed rows or a truncated first page cannot establish absence' do
    next_page = stub_list(page: 2)
    [
      '{}', '[]', payload([], total: -1), payload([], total: 1), payload([], current_page: 2),
      payload([], per_page: '20'), payload([], last_page: 2), payload([nil]), payload([{}]),
      payload([{ id: ' ' }]), payload([{ id: 1 }, { id: '1' }]), payload(rows, total: 61)
    ].each do |body|
      stub_list.to_return(body: body)
      assert_state(:incomplete) { @client.list('orders', **SEARCH) }
    end
    assert_not_requested next_page
  end

  test 'changes in total, duplicate IDs and truncated results invalidate all pages' do
    stub_list.to_return(body: payload(rows, total: 21))
    [
      payload([{ id: 21 }, { id: 22 }], total: 22, current_page: 2),
      payload([{ id: '1', name: 'changed' }], total: 21, current_page: 2),
      payload([], total: 21, current_page: 2)
    ].each do |body|
      stub_list(page: 2).to_return(body: body)
      assert_state(:incomplete) { @client.list('orders', **SEARCH) }
    end
  end

  test 'redirects never forward the API key' do
    url = 'https://elsewhere.example.test/redirect'
    stub_list.to_return(status: 302, headers: { 'Location' => url })
    assert_state(:error) { @client.list('orders', **SEARCH) }
    assert_not_requested :any, url
  end

  { 401 => :restricted, 403 => :restricted, 429 => :rate_limited, 500 => :error }.each do |code, state|
    test "HTTP #{code} returns only #{state} without retrying" do
      request = stub_list.to_return(status: code, body: 'private-provider-message')
      assert_state(state) { @client.list('orders', **SEARCH) }
      assert_requested request, times: 1
    end
  end

  test 'invalid JSON and network errors do not expose the underlying cause' do
    stub_list.to_return(body: 'private-invalid-json')
    assert_state(:error) { @client.list('orders', **SEARCH) }
    stub_list.to_raise(IOError.new("#{KEY} #{SEARCH[:search]}"))
    assert_state(:error) { @client.list('orders', **SEARCH) }
  end

  test 'an HTTP timeout returns a safe error without retrying' do
    request = stub_list.to_raise(Net::ReadTimeout.new)
    assert_state(:error) { @client.list('orders', **SEARCH) }
    assert_requested request, times: 1
  end

  test 'an outer ShopifyContext deadline is never swallowed' do
    stub_list.to_raise(Timeout::Error.new)
    assert_raises(Timeout::Error) { @client.list('orders', **SEARCH) }
  end

  private

  def assert_state(state, &block)
    error = assert_raises(Whatsapp::MartzClient::Error, &block)
    assert_equal state, error.state
    assert_equal state.to_s, error.message
    assert_nil error.cause
  end

  def stub_list(resource = 'orders', filters = SEARCH, page: 1)
    stub_request(:get, "#{BASE}/#{resource}").with(
      headers: { 'X-API-KEY' => KEY, 'Accept' => 'application/json' },
      query: filters.merge(page: page, per_page: 20).transform_values(&:to_s)
    )
  end

  def rows = (1..20).map { |id| { id: id } }

  def payload(data, total: data.length, **meta)
    defaults = { total: total, per_page: 20, current_page: 1, last_page: [(total / 20.0).ceil, 1].max }
    { meta: defaults.merge(meta), data: data }.to_json
  end
end
