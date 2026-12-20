# frozen_string_literal: true

require 'test_helper'
require 'webmock/minitest'
require_relative '../../support/whatsapp_shopify'

class WhatsappPodeTrocarTest < ActiveSupport::TestCase
  include WhatsappShopify
  self.fixture_table_names = []

  ENDPOINT = 'https://app.podetrocar.com.br/api/v1/exchange_requests'

  setup do
    shopify_fixtures
    @phone = @candidates.first.dig('defaultPhoneNumber', 'phoneNumber')
  end
  teardown { WebMock.reset! }

  test 'pending, approved, received and refunding stay open while completed and rejected go to history' do
    rows = %w[pending approved received refunding completed rejected].map.with_index(1) do |status, index|
      exchange(index, status: status)
    end
    stub_page(rows)

    result = lookup
    assert_equal %w[PT-1 PT-2 PT-3 PT-4], result.fetch(:items).pluck(:protocol).sort
    assert_equal %w[PT-5 PT-6], result.fetch(:history).pluck(:protocol).sort
  end

  test 'tracking, panel, coupon and refund amounts are visible without private customer or payment data' do
    row = exchange
    row[:customer][:document] = 'private-document'
    row[:refunds].first[:pix_key] = 'private-pix-key'
    row[:internal_notes] = 'private-note'
    stub_page([row])

    result = lookup
    item = result.fetch(:items).sole
    assert_equal row[:protocol], item[:protocol]
    assert_equal row[:return_tracking_code], item[:tracking]
    assert_equal row[:panel_url], item[:panel_url]
    assert_equal row.dig(:coupon, :code), item.dig(:coupon, :code)
    assert_equal 42.5, item.fetch(:refunds).sole.fetch(:amount).to_f
    [EMAIL, @phone.delete_prefix('+'), 'private-document', 'private-pix-key', 'private-note'].each do |value|
      refute_includes result.to_json, value
    end
  end

  test 'the last page can contain an open exchange after a full page of history' do
    first = stub_page((1..100).map { |i| exchange(i, status: 'completed') }, total: 101)
    last = stub_page([exchange(101)], page: 2, total: 101)

    assert_equal 'PT-101', lookup.fetch(:items).sole.fetch(:protocol)
    assert_requested first
    assert_requested last
  end

  test 'external and lookalike panel hosts never reach the conversation' do
    urls = %w[https://external.example.test/receipt https://app.podetrocar.com.br.example.test/request
              https://app.podetrocar.com.br/request?private=1 https://app.podetrocar.com.br/request#secret
              http://app.podetrocar.com.br/request https://app.podetrocar.com.br:8080/request]
    stub_page(urls.map.with_index(1) { |url, i| exchange(i, panel_url: url) })

    result = lookup
    assert_equal urls.length, result.fetch(:items).length
    urls.each { |url| refute_includes result.to_json, url }
  end

  test 'a verified order can have a numeric ID and no phone on the exchange' do
    stub_page([exchange(order_id: 1, order_number: '5001', customer: { email: EMAIL.upcase })])
    assert_equal 'PT-1', lookup.fetch(:items).sole[:protocol]
  end

  test 'without an order email the exchange must have the same full phone' do
    @orders.first['email'] = nil
    stub_page([exchange(1, customer: { phone: '(11) 8888-7777' }), exchange(2, customer: { phone: nil })])
    result = lookup
    assert_equal 'PT-1', result.fetch(:items).sole[:protocol]
    assert result[:partial]
  end

  test 'manual confirmation verifies the purchase even when WhatsApp has a different number' do
    stub_page([exchange, exchange(2, status: 'completed', customer: { email: EMAIL.upcase })])
    @phone = '+5521988887777'

    assert_empty lookup(confirmed_customer_id: nil).fetch(:items)
    result = lookup(confirmed_customer_id: GID)
    assert_equal 'PT-1', result.fetch(:items).sole[:protocol]
    assert_equal 'PT-2', result.fetch(:history).sole[:protocol]
    refute result[:partial]
  end

  test 'manual confirmation requires a full customer GID and rejects mixed or missing owners before querying' do
    assert_equal :incomplete, lookup(confirmed_customer_id: OTHER)[:state]
    @orders << @orders.first.merge('id' => 'gid://shopify/Order/2', 'name' => '#5002', 'customer' => { 'id' => OTHER })
    assert_equal :incomplete, lookup(confirmed_customer_id: GID)[:state]
    @orders.last['customer'] = nil
    assert_equal :incomplete, lookup(confirmed_customer_id: GID)[:state]
    @orders.each { |order| order['customer'] = { 'id' => '42' } }
    assert_equal :incomplete, lookup(confirmed_customer_id: '42')[:state]
    assert_not_requested :any, /.*/
  end

  test 'matching purchase email permits any phone on that order or no exchange phone' do
    @orders.first['billingAddress'] = { 'phone' => '+5521988887777' }
    stub_page([exchange, exchange(2, customer: { email: EMAIL, phone: '(21) 98888-7777' }),
               exchange(3, customer: { email: EMAIL }), exchange(4, customer: { email: EMAIL, phone: '+5531988887777' })])
    @phone = '+5531988887777'

    result = lookup(confirmed_customer_id: GID)
    assert_equal %w[PT-1 PT-2 PT-3], result.fetch(:items).pluck(:protocol).sort
    assert result[:partial]
  end

  test 'a confirmed order with no recorded phone still requires its exact email' do
    @orders.first.delete('shippingAddress')
    stub_page([exchange, exchange(2, customer: { phone: @phone })])
    @phone = nil
    result = lookup(confirmed_customer_id: GID)
    assert_equal 'PT-1', result.fetch(:items).sole[:protocol]
    assert result[:partial]
  end

  test 'without email a confirmed order cannot borrow the phone from WhatsApp or a different purchase' do
    @orders.first['email'] = nil
    @orders << @orders.first.merge('id' => 'gid://shopify/Order/2', 'name' => '#5002',
                                  'phone' => '+5521988887777', 'shippingAddress' => nil)
    @phone = '+5531988887777'
    stub_page([exchange(1, customer: { phone: '+5511988887777' }), exchange(2, customer: { phone: '+5521988887777' }),
               exchange(3), exchange(4, customer: {}), exchange(5, order_id: '2', order_number: '5002',
                                                               customer: { phone: '(21) 8888-7777' })])
    result = lookup(confirmed_customer_id: GID)
    assert_equal %w[PT-1 PT-5], result.fetch(:items).pluck(:protocol).sort
    assert result[:partial]
  end

  test 'conflicting order phones cannot verify a manually confirmed exchange without purchase email' do
    @orders.first.merge!('email' => nil, 'phone' => '+5521988887777')
    stub_page([exchange])
    result = lookup(confirmed_customer_id: GID)
    assert_empty result.fetch(:items)
    assert result[:partial]
  end

  test 'orders cannot borrow the email of another purchase' do
    @orders << @orders.first.merge('id' => 'gid://shopify/Order/2', 'name' => '#5002', 'email' => 'other@example.test')
    stub_page([exchange(order_id: '2', order_number: '#5002')])
    result = lookup
    assert_empty result.fetch(:items)
    assert result[:partial]
  end

  test 'an empty page is distinct from a truncated one' do
    stub_page([])
    result = lookup
    assert_empty result.fetch(:items)
    refute result[:partial]

    stub_page([], total: 2)
    assert lookup.fetch(:partial)
  end

  test 'limited scans do not claim all requests were checked' do
    @orders = (1..6).map do |i|
      @orders.first.merge('id' => "gid://shopify/Order/#{i}", 'name' => "#50#{i}", 'email' => "user#{i}@example.test")
    end
    pages = stub_page([])
    assert lookup.fetch(:partial)
    assert_requested pages, times: Whatsapp::PodeTrocar::MAX_PAGES
  end

  test 'redirects are never followed with credentials' do
    stub_lookup.to_return(status: 302, headers: { 'Location' => 'https://elsewhere.example.test/redirect' })
    assert_equal :error, lookup[:state]
    assert_not_requested :get, 'https://elsewhere.example.test/redirect'
  end

  { order_id: '2', order_number: '#5002', email: 'other@example.test',
    phone: '+5521988887777', platform: 'other' }.each do |field, different_value|
    test "a conflicting #{field} prevents disclosure even when every other field matches" do
      row = exchange
      target = %i[email phone].include?(field) ? row[:customer] : row
      target[field] = different_value
      request = stub_page([row])

      [lookup, lookup(confirmed_customer_id: GID)].each do |result|
        assert_empty result.fetch(:items)
        assert_empty result.fetch(:history)
        refute_includes result.to_json, row[:protocol]
        refute_includes result.to_json, row.dig(:coupon, :code)
      end
      assert_requested request, times: 2
    end
  end

  { 401 => :restricted, 403 => :restricted, 429 => :rate_limited, 500 => :error, 503 => :error }.each do |code, state|
    test "HTTP #{code} returns #{state} without exposing the provider response" do
      stub_lookup.to_return(status: code, body: { error: 'private-provider-response' }.to_json)
      result = lookup
      assert_equal state, result[:state]
      refute_includes result.to_json, 'private-provider-response'
    end
  end

  test 'a timeout returns an error' do
    stub_lookup.to_timeout
    assert_equal :error, lookup[:state]
  end

  test 'missing credentials prevent any request' do
    assert_equal :unconfigured, lookup(client_id: '')[:state]
    assert_equal :unconfigured, lookup(client_secret: '')[:state]
    assert_not_requested :any, /.*/
  end

  private

  def lookup(client_id: 'test', client_secret: 'test', **options)
    Whatsapp::PodeTrocar.new(client_id: client_id, client_secret: client_secret)
      .call(orders: @orders, phone: @phone, **options)
  end

  def stub_lookup(page = 1)
    stub_request(:get, ENDPOINT).with(basic_auth: %w[test test],
      query: hash_including('page' => page.to_s, 'per_page' => '100')) do |request|
      request.uri.query_values['q'].present?
    end
  end

  def stub_page(rows, page: 1, total: rows.length)
    meta = { page: page, per_page: 100, total_count: total, total_pages: (total / 100.0).ceil }
    stub_lookup(page).to_return(status: 200, headers: { 'Content-Type' => 'application/json' },
      body: { data: rows, meta: meta }.to_json)
  end

  def exchange(index = 1, **overrides)
    id = format('123e4567-e89b-42d3-a456-%012d', index)
    { id: id, protocol: "PT-#{index}", order_id: '1', order_number: @orders.first.fetch('name'),
      platform: 'shopify', status: 'approved', kind: 'exchange', customer: { email: EMAIL, phone: @phone },
      return_tracking_code: 'BR123', panel_url: "https://app.podetrocar.com.br/exchange_requests/#{id}",
      created_at: @orders.first.fetch('createdAt'),
      coupon: { code: 'PESSOAL', amount: 75, expires_at: 1.day.from_now.iso8601 },
      refunds: [{ status: 'done', amount: 42.5 }] }.merge(overrides)
  end
end
