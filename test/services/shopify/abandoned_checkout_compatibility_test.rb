# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'webmock/minitest'

class ShopifyAbandonedCheckoutCompatibilityTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  URL = %r{\Ahttps://chasebrasil\.myshopify\.com/admin/api/[^/]+/checkouts\.json}
  HEADERS = { 'Content-Type' => 'application/json' }.freeze
  Campaign = Struct.new(:id, :name, :sync_from_date, :start_date)
  Response = Struct.new(:body, :next_page_info)

  setup do
    @previous = ENV['CHASE_ORDERS_TOKEN']
    ENV['CHASE_ORDERS_TOKEN'] = 'synthetic-shopify-checkouts'
    @since = Time.iso8601('2026-12-10T03:00:00Z')
    @service = ShopifyAbandonedCheckoutService.new
  end

  teardown { ENV['CHASE_ORDERS_TOKEN'] = @previous }

  test 'a genuine empty page is distinct from throttling, timeout and missing data' do
    request = stub_request(:get, URL).to_return(
      { status: 429, headers: HEADERS.merge('Retry-After' => '2'), body: { errors: 'throttled' }.to_json },
      { headers: HEADERS, body: {}.to_json },
      { headers: HEADERS, body: { checkouts: [] }.to_json }
    ).then.to_timeout

    assert_raises(StandardError) { @service.fetch_abandoned_checkouts(since: @since) }
    assert_raises(ShopifyAbandonedCheckoutService::IncompletePage) { @service.fetch_abandoned_checkouts(since: @since) }
    assert_empty @service.fetch_abandoned_checkouts(since: @since)
    assert_raises(StandardError) { @service.fetch_abandoned_checkouts(since: @since) }
    assert_requested request, times: 4
  end

  test 'failed continuation restarts at the same date and returns each checkout once' do
    queries = []
    responses = [page([1], 'next'), IOError.new('unavailable'), page([1], 'next'), page([1, 2])]
    request = lambda do |path:, query:|
      assert_equal 'checkouts', path
      queries << query
      result = responses.shift
      raise result if result.is_a?(Exception)
      result
    end
    @service.instance_variable_get(:@client).stub(:get, request) do
      assert_raises(IOError) { @service.fetch_abandoned_checkouts(since: @since) }
      assert_equal [1, 2], @service.fetch_abandoned_checkouts(since: @since).pluck(:checkout_id)
    end
    assert_equal({ status: 'open', created_at_min: @since.iso8601, limit: 250 }, queries.first)
    assert_equal({ page_info: 'next', limit: 250 }, queries.second)
    assert_equal queries.first(2), queries.last(2)
  end

  test 'repeated cursor cannot trap the default worker in an infinite loop' do
    @service.instance_variable_get(:@client).stub(:get, page([1], 'again')) do
      assert_raises(ShopifyAbandonedCheckoutService::IncompletePage) { @service.fetch_abandoned_checkouts(since: @since) }
    end
  end

  test 'the job reports failed campaigns, distributes only complete responses and continues the others' do
    campaigns = [Campaign.new(1, 'A', @since, nil), Campaign.new(2, 'B', nil, @since)]
    scope = Object.new
    scope.define_singleton_method(:where) { |**| campaigns }
    calls = 0
    fetch = lambda do |since:|
      calls += 1
      assert_equal @since, since
      raise IOError, 'synthetic private data' if calls == 1
      [{ checkout_id: 2 }]
    end
    distributor = Minitest::Mock.new
    distributor.expect(:redistribute_pending_tasks, nil)
    distributor.expect(:distribute_tasks, nil, [[{ checkout_id: 2 }]])
    MarketingCampaign.stub(:status_active, scope) do
      ShopifyAbandonedCheckoutService.stub(:new, @service) do
        @service.stub(:fetch_abandoned_checkouts, fetch) do
          MarketingTaskDistributorService.stub(:new, ->(campaign) { assert_equal 2, campaign.id; distributor }) do
            error = assert_raises(SyncAbandonedCheckoutsJob::SyncFailed) { SyncAbandonedCheckoutsJob.new.perform }
            assert_match(/campanhas 1\z/, error.message)
            assert_not_includes error.message, 'synthetic private data'
          end
        end
      end
    end
    assert_equal 2, calls
    distributor.verify
  end

  private

  def page(ids, cursor = nil)
    Response.new({ 'checkouts' => ids.map { |id| { 'id' => id } } }, cursor)
  end
end
