# frozen_string_literal: true

module Whatsapp
  # O catálogo de descontos não aceita um filtro por cliente. Compartilhe só
  # os IDs por página. Valor, vínculo e validade são relidos antes de exibir.
  class PersonalCoupons
    TYPES = %w[DiscountCodeBasic DiscountCodeFreeShipping DiscountCodeBxgy].freeze
    OWNER = 'context { __typename ... on DiscountCustomers { customers { id } } }'
    INDEX = <<~GRAPHQL
      query PersonalCouponIndex($after: String) {
        codeDiscountNodes(first: 100, query: "status:active", sortKey: CREATED_AT, reverse: true, after: $after) {
          pageInfo { hasNextPage endCursor }
          nodes { id codeDiscount {
            #{TYPES.map { |type| "... on #{type} { #{OWNER} }" }.join("\n")}
          } }
        }
      }
    GRAPHQL
    FIELDS = <<~GRAPHQL
      status startsAt endsAt summary usageLimit asyncUsageCount appliesOncePerCustomer
      codes(first: 2) { nodes { code } }
      #{OWNER}
    GRAPHQL
    DETAILS = <<~GRAPHQL
      query PersonalCouponDetails($ids: [ID!]!) {
        nodes(ids: $ids) {
          ... on DiscountCodeNode {
            id codeDiscount {
              ... on DiscountCodeBasic {
                #{FIELDS}
                customerGets { value {
                  ... on DiscountPercentage { percentage }
                  ... on DiscountAmount { amount { amount currencyCode } }
                } }
              }
              ... on DiscountCodeFreeShipping { #{FIELDS} }
              ... on DiscountCodeBxgy { #{FIELDS} }
            }
          }
        }
      }
    GRAPHQL

    def initialize(query)
      @query = query
    end

    def call(gid, after: nil)
      ids = []
      3.times do
        page = index(after)
        ids.concat(page.fetch(:owners).fetch(gid, []))
        after = page[:next]
        break unless after
      end

      # A paginação de nodes preserva a ordem do índice, do mais novo ao mais antigo.
      items = ids.uniq.each_slice(30).flat_map do |batch|
        @query.call(DETAILS, ids: batch).fetch('nodes').compact.filter_map do |node|
          data = node.fetch('codeDiscount')
          coupon(data) if owner(data) == gid
        end
      end
      { items: items, next: after }.compact
    end

    private

    def index(after)
      key = "wa:discount-owners:v1:#{Digest::SHA256.hexdigest(after.to_s)}"
      Rails.cache.fetch(key, expires_in: 2.minutes) do
        page = @query.call(INDEX, after: after).fetch('codeDiscountNodes')
        info = page.fetch('pageInfo')
        owners = {}
        page.fetch('nodes').each do |node|
          gid = owner(node.fetch('codeDiscount'))
          (owners[gid] ||= []) << node.fetch('id') if gid
        end
        cursor = info['endCursor'].presence || raise(ShopifyContext::Incomplete) if info.fetch('hasNextPage')
        { owners: owners, next: cursor }
      end
    end

    def owner(data)
      context = data['context']
      return unless context && context['__typename'] == 'DiscountCustomers'
      customers = context.fetch('customers')
      customers.first.fetch('id') if customers.size == 1
    end

    def coupon(data)
      return unless data.fetch('status') == 'ACTIVE'
      return if Time.iso8601(data.fetch('startsAt')).future?
      return if data['endsAt'] && Time.iso8601(data['endsAt']) <= Time.current
      uses = data.fetch('asyncUsageCount')
      return if data['usageLimit'] && uses >= data['usageLimit']
      return if data.fetch('appliesOncePerCustomer') && uses.positive?

      # Um lote de códigos não identifica qual foi entregue à cliente.
      codes = data.fetch('codes').fetch('nodes')
      return unless codes.one? && codes.first['code'].present?
      value = data.dig('customerGets', 'value') || {}
      { codigo: codes.first['code'], status: 'Ativo', validade: data['endsAt'], resumo: data['summary'],
        percentual: value['percentage'], valor: value['amount'] }.compact
    end
  end
end
