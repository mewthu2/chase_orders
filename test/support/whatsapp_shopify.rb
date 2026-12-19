# frozen_string_literal: true

module WhatsappShopify
  GID = 'gid://shopify/Customer/42'
  OTHER = 'gid://shopify/Customer/84'
  EMAIL = 'ana@example.test'

  def shopify_fixtures
    @queries = []
    @shopify_customer = { 'id' => GID, 'defaultEmailAddress' => { 'emailAddress' => EMAIL } }
    @candidates = [{ 'id' => GID, 'defaultPhoneNumber' => { 'phoneNumber' => '+5511988887777' } }]
    @orders = [{ 'id' => 'gid://shopify/Order/1', 'name' => '#5001', 'email' => EMAIL,
                 'customer' => { 'id' => GID }, 'phone' => nil, 'shippingAddress' => { 'phone' => '(11) 8888-7777' },
                 'createdAt' => '2026-09-12T12:00:00Z', 'displayFinancialStatus' => 'PAID',
                 'displayFulfillmentStatus' => 'FULFILLED',
                 'totalPriceSet' => { 'shopMoney' => { 'amount' => '140.90', 'currencyCode' => 'BRL' } },
                 'fulfillments' => [{ 'displayStatus' => 'IN_TRANSIT', 'trackingInfo' => [
                   { 'number' => 'BR123', 'url' => 'https://tracking.example.test/BR123', 'company' => 'Correios' }
                 ] }] }]
    @carts = [{ 'id' => 'c1', 'customer' => { 'id' => GID }, 'completedAt' => nil,
                'createdAt' => '2026-09-14T12:00:00Z', 'lineItemsQuantity' => 3,
                'abandonedCheckoutUrl' => 'https://checkout.example.test/recovery',
                'totalPriceSet' => { 'shopMoney' => { 'amount' => '120', 'currencyCode' => 'BRL' } } }]
    @coupons = [discount('PESSOAL')]
  end

  def discount(code, owners: [GID], **fields)
    { 'id' => "gid://shopify/DiscountCodeNode/#{code}", 'codeDiscount' => {
      'context' => { '__typename' => 'DiscountCustomers', 'customers' => owners.map { |id| { 'id' => id } } },
      'status' => 'ACTIVE', 'startsAt' => 1.day.ago.iso8601, 'endsAt' => 1.day.from_now.iso8601,
      'usageLimit' => 1, 'asyncUsageCount' => 0, 'appliesOncePerCustomer' => true,
      'codes' => { 'nodes' => [{ 'code' => code }] },
      'customerGets' => { 'value' => { 'percentage' => 0.15 } }
    }.merge(fields.stringify_keys) }
  end

  def page(nodes, cursor = nil)
    { 'nodes' => nodes, 'pageInfo' => { 'hasNextPage' => !!cursor, 'endCursor' => cursor } }
  end

  def graphql(document, variables)
    name = document[/query (\w+)/, 1]
    @queries << [name, variables]
    data = case name
           when 'ConfirmedCustomer' then { 'customer' => @shopify_customer }
           when 'ContactCandidates' then { 'customers' => page(@candidates) }
           when 'ContactOrders' then { 'orders' => page(@orders) }
           when 'ContactCarts' then { 'abandonedCheckouts' => page(@carts) }
           when 'PersonalCouponIndex' then { 'codeDiscountNodes' => page(@coupons) }
           when 'PersonalCouponDetails' then { 'nodes' => @coupons.select { |c| variables[:ids].include?(c['id']) } }
           else raise "Unexpected query #{name}"
           end
    { 'data' => data }
  end

  def with_shopify
    responder = method(:graphql)
    client = Object.new
    client.define_singleton_method(:query) { |query:, variables:| Struct.new(:body).new(responder.call(query, variables)) }
    Whatsapp::AgentTools.stub(:shopify_client, client) { yield }
  end
end
