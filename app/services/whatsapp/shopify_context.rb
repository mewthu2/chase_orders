# frozen_string_literal: true

require 'timeout'

module Whatsapp
  # Uma consulta por conversa, independente do polling das mensagens. O navegador
  # e o modelo nunca escolhem o telefone, a loja ou o ID Shopify a consultar.
  class ShopifyContext
    class Incomplete < StandardError; end
    class Denied < StandardError; end
    VERSION = '2026-07' # mesma versão do gateway de cashback (DiscountCustomers)
    CUSTOMERS = <<~GRAPHQL
      query ContactCandidates($q: String!) {
        customers(first: 20, query: $q) {
          nodes { id defaultPhoneNumber { phoneNumber } }
          pageInfo { hasNextPage }
        }
      }
    GRAPHQL
    CONFIRMED_CUSTOMER = <<~GRAPHQL
      query ConfirmedCustomer($id: ID!) {
        customer(id: $id) {
          id
          defaultEmailAddress { emailAddress }
          defaultPhoneNumber { phoneNumber }
        }
      }
    GRAPHQL
    ORDERS = <<~GRAPHQL
      query ContactOrders($q: String!, $after: String) {
        orders(first: 20, sortKey: CREATED_AT, reverse: true, query: $q, after: $after) {
          pageInfo { hasNextPage endCursor }
          nodes {
            id name createdAt cancelledAt phone email customer { id }
            customAttributes { key value }
            billingAddress { phone } shippingAddress { phone }
            displayFinancialStatus displayFulfillmentStatus
            totalPriceSet { shopMoney { amount currencyCode } }
            totalDiscountsSet { shopMoney { amount currencyCode } }
            totalShippingPriceSet { shopMoney { amount currencyCode } }
            lineItems(first: 10) { nodes { name quantity } }
            fulfillments { displayStatus trackingInfo { number url company } }
          }
        }
      }
    GRAPHQL
    CARTS = <<~GRAPHQL
      query ContactCarts($q: String!, $after: String, $link: Boolean!) {
        abandonedCheckouts(first: 40, query: $q, after: $after, sortKey: CREATED_AT, reverse: true) {
          pageInfo { hasNextPage endCursor }
          nodes {
            id createdAt completedAt customer { id } billingAddress { phone } shippingAddress { phone }
            abandonedCheckoutUrl @include(if: $link)
            lineItemsQuantity totalPriceSet { shopMoney { amount currencyCode } }
          }
        }
      }
    GRAPHQL

    def self.allowed?(user)
      user&.active? && user.can_access_screen?('customers') && user.can_access_screen?('orders')
    end

    def self.customer_gid(value)
      id = value.to_s.delete_prefix('gid://shopify/Customer/')
      "gid://shopify/Customer/#{id}" if id.match?(/\A[1-9]\d*\z/)
    end

    def initialize(contact, graphql: nil)
      @contact = contact
      @graphql = graphql
      @numbers = Phone.checkout_numbers(contact.phone)
    end

    # O cadastro atual é uma pista de busca, nunca prova de compra. A Shopify
    # aceita buscas livres e customer_id em orders, não um filtro phone:.
    def resolve
      return @state if @state

      # Leituras do banco antes do Timeout: interromper uma consulta no meio deixa a conexão inutilizável.
      jid = @contact.provider_jid
      lid = jid.to_s.end_with?('@lid')
      confirmed = @contact.aliases.pluck(:jid).filter_map { |alias_jid| Phone.from_jid(alias_jid) } if lid
      linked = @contact.customer
      @state = protect do
        next :no_phone if @contact.group? || @numbers.empty?
        # Apenas o PN confirmado pelo provedor. Um LID numérico nunca é um telefone.
        if lid
          next :no_phone if confirmed.empty?
          next :ambiguous unless confirmed.all? { |phone| matches?(phone) }
        elsif jid.present? && !matches?(Phone.from_jid(jid))
          next :ambiguous
        end
        candidates = query(CUSTOMERS, q: @numbers.map { |n| "phone:+#{n}" }.join(' OR ')).fetch('customers')
        next :incomplete if candidates.fetch('pageInfo').fetch('hasNextPage')
        ids = candidates.fetch('nodes').filter_map do |c|
          c.fetch('id') if matches?(c.dig('defaultPhoneNumber', 'phoneNumber'))
        end.uniq
        next :ambiguous if ids.many?

        linked_id = linked&.shopify_customer_id.to_s.delete_prefix('gid://shopify/Customer/')
        hints = ids.map { |id| numeric_id(id) }
        hints << linked_id if linked_id.match?(/\A[1-9]\d*\z/)
        terms = phone_terms + hints.uniq.map { |id| "customer_id:#{id}" }
        @orders = pages(ORDERS, 'orders', q: terms.join(' OR ')).select do |row|
          phones(row).any? { |phone| matches?(phone) }
        end
        next :not_found if @orders.empty?
        next :ambiguous if @orders.any? { |row| conflicting_phone?(row) }

        owners = @orders.map { |o| o.dig('customer', 'id') }.uniq
        next :ambiguous unless owners.size == 1 && owners.first && (ids | owners).one?
        @gid = owners.first
        @customer_id = numeric_id(@gid)
        next :conflict if linked && linked_id != @customer_id
        :matched
      end
    end

    def call(coupon_after: nil, include_exchanges: false, use_confirmation: false, include_martz: false)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      # Só a visão geral da atendente usa a confirmação. O agente continua
      # exigindo a comprovação pelo telefone e pelas mensagens da cliente.
      manual = use_confirmation && @contact.confirmed_shopify_customer_id.present?
      state = manual ? resolve_confirmed : resolve
      return { state: state } unless state == :matched

      data = { state: :matched, orders: @orders.map { |o| panel_order(o) } }
      # O titular na Shopify pode mudar sem atualizar o contato no Honey.
      # Permite comparar páginas sem entregar o ID da cliente ao navegador.
      if include_martz
        key = Rails.application.key_generator.generate_key('whatsapp/coupon-owner')
        data[:coupon_owner] = OpenSSL::HMAC.hexdigest('SHA256', key, "#{@contact.id}/#{@gid}")
      end
      data[:identity_confirmed] = true if manual
      data[:carts] = section { carts } unless coupon_after
      coupons = PersonalCoupons.new(method(:query))
      data[:coupons] = section { coupons.call(@gid, after: coupon_after) }
      # A consulta do agente não inclui protocolos, vales ou reembolsos.
      if include_exchanges
        data[:exchanges] = section do
          next { items: [], history: [] } if @orders.empty?

          args = { orders: @orders.map { |o| o.except('customAttributes') }, phone: @contact.phone }
          args[:confirmed_customer_id] = @gid if manual
          PodeTrocar.new.call(**args)
        end
      end
      # Preserve os resultados anteriores se a consulta já estiver demorada.
      # A continuação pagina somente o catálogo Shopify.
      if include_martz && !coupon_after
        remaining = 25 - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
        data[:martz] = if remaining.positive?
          section(timeout: [remaining, 7].min) do
            MartzBonuses.new(coupons).call(gid: @gid, orders: @orders, profile: @profile)
          end
        else
          { state: :incomplete }
        end
      end
      data
    end

    # O agente deve conferir o e-mail do pedido que a própria cliente escreveu.
    # Uma troca automática exige também o número do MESMO pedido.
    def verified_orders(email)
      return [] unless %i[matched conflict].include?(resolve) && email.present?
      @orders.select { |row| row['email'].to_s.strip.casecmp?(email) }
    end

    def correction_for(email, numbers)
      return if @contact.confirmed_shopify_customer_id.present?
      return unless resolve == :conflict && numbers.one?
      return unless verified_orders(email).one? { |row| row['name'].to_s.delete_prefix('#') == numbers.first }
      Customer.where(shopify_customer_id: [@customer_id, @gid]).limit(2).to_a.then { |rows| rows.first if rows.one? }
    end

    def summary(row)
      result = AgentTools.order_summary(row)
      result[:rastreio].each do |track|
        track[:link] = https_link(track[:link])
        track.compact!
      end
      result.merge(moeda: row.dig('totalPriceSet', 'shopMoney', 'currencyCode'),
                   frete: row.dig('totalShippingPriceSet', 'shopMoney'),
                   desconto: row.dig('totalDiscountsSet', 'shopMoney')).compact
    end

    private

    def resolve_confirmed
      return :no_phone if @contact.group?
      id = @contact.confirmed_shopify_customer_id
      @gid = self.class.customer_gid(id)
      return :conflict unless @gid && @contact.customer&.shopify_customer_id == id

      protect do
        @profile = query(CONFIRMED_CUSTOMER, id: @gid).fetch('customer')
        next :conflict unless @profile && @profile['id'] == @gid

        @orders = pages(ORDERS, 'orders', q: "customer_id:#{numeric_id(@gid)}").select do |row|
          row.dig('customer', 'id') == @gid
        end
        :matched
      end
    end

    # O agente usa summary. Somente o painel recebe os nomes registrados na venda.
    def panel_order(row)
      summary(row).merge(loja: order_attribute(row, 'location_name'),
                         vendedora: order_attribute(row, 'staff_name')).compact
    end

    def order_attribute(row, key)
      values = Array(row['customAttributes']).filter_map do |attr|
        next unless attr.is_a?(Hash) && attr['key'] == key && attr['value'].is_a?(String)

        attr['value'].squish.presence
      end.uniq
      values.first if values.one?
    end

    def numeric_id(gid)
      gid.to_s[%r{\Agid://shopify/Customer/([1-9]\d*)\z}, 1] || raise(Incomplete)
    end

    def matches?(phone) = (@numbers & Phone.checkout_numbers(phone)).any?

    def phones(row)
      [row['phone'], row.dig('billingAddress', 'phone'), row.dig('shippingAddress', 'phone')].compact_blank
    end

    def conflicting_phone?(row) = phones(row).any? { |phone| !matches?(phone) }

    def phone_terms(numbers = @numbers)
      numbers.flat_map { |n| n.start_with?('55') ? [n, n[2..]] : [n] }.map { |n| %("#{n}") }
    end

    # A Shopify aceita busca textual de carrinhos. A propriedade é sempre
    # conferida pelo ID, mesmo quando o e-mail ou o telefone é compartilhado.
    def cart_terms
      emails = @orders.filter_map { |o| o['email'] }
      numbers = @numbers
      if @profile
        emails.unshift(@profile.dig('defaultEmailAddress', 'emailAddress'))
        checkout_phones = [@profile.dig('defaultPhoneNumber', 'phoneNumber')] + @orders.flat_map { |o| phones(o) }
        numbers = checkout_phones.flat_map { |phone| Phone.checkout_numbers(phone) }.uniq
      end
      emails = emails.compact.uniq.select { |e| e.match?(/\A[\w.+-]+@[\w.-]+\z/) }
      emails = emails.first(5) unless @profile
      phone_terms(numbers) + emails.map { |email| %("#{email}") }
    end

    def carts(link: true)
      terms = cart_terms
      return { state: :incomplete } if terms.empty?

      q = "status:open recovery_state:not_recovered (#{terms.join(' OR ')})"
      rows = pages(CARTS, 'abandonedCheckouts', q: q, link: link).filter_map do |row|
        next if row.fetch('completedAt') || row.dig('customer', 'id') != @gid
        next if !@profile && conflicting_phone?(row)

        { data: row['createdAt'], quantidade: row['lineItemsQuantity'], total: row.dig('totalPriceSet', 'shopMoney'),
          link: https_link(row['abandonedCheckoutUrl']) }.compact
      end
      { items: rows, link_restricted: !link }
    rescue Denied
      raise unless link
      carts(link: false)
    end

    def https_link(url)
      uri = URI.parse(url.to_s)
      url if uri.is_a?(URI::HTTPS) && uri.host.present? && !uri.userinfo && !url.include?('\\')
    rescue URI::InvalidURIError
      nil
    end

    def pages(document, field, **variables)
      rows = []
      cursor = nil
      5.times do
        page = query(document, **variables, after: cursor).fetch(field)
        rows.concat(page.fetch('nodes'))
        info = page.fetch('pageInfo')
        return rows.uniq { |row| row.fetch('id') } if info.fetch('hasNextPage') == false
        cursor = info['endCursor'].presence || raise(Incomplete)
      end
      # Não afirme unicidade nem conte um resultado parcial.
      raise Incomplete
    end

    def section(timeout: 7)
      result = protect(timeout: timeout) { yield }
      result.is_a?(Hash) ? result : { state: result }
    end

    def protect(timeout: 7)
      Timeout.timeout(timeout) { yield }
    rescue Denied
      :restricted
    rescue Incomplete
      :incomplete
    rescue StandardError => e
      Rails.logger.warn("Whatsapp::ShopifyContext #{e.class}")
      :error
    end

    def query(document, variables)
      body = if @graphql
        @graphql.call(document, variables)
      else
        @client ||= AgentTools.shopify_client(api_version: VERSION)
        @client.query(query: document, variables: variables).body
      end
      if body['errors'].present?
        raise Denied if body['errors'].any? { |e| e.dig('extensions', 'code') == 'ACCESS_DENIED' || e['message'].to_s.match?(/access denied|not approved/i) }
        raise 'Shopify GraphQL'
      end
      raise Incomplete if Array(body.dig('extensions', 'search')).any? { |s| s['warnings'].present? }
      body.fetch('data')
    rescue ShopifyAPI::Errors::HttpResponseError => e
      raise Denied if [401, 403].include?(e.response.code)
      raise
    end
  end
end
