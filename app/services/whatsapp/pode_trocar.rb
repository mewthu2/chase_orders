# frozen_string_literal: true

require 'net/http'
require 'json'
require 'time'

module Whatsapp
  # Consulta somente os pedidos já identificados por ShopifyContext.
  # A busca q também encontra nomes e protocolos. Nunca basta para liberar uma troca.
  class PodeTrocar
    HOST = 'app.podetrocar.com.br'
    PER_PAGE = 100
    MAX_PAGES = 5
    OPEN = %w[pending approved received refunding].freeze
    CLOSED = %w[completed rejected].freeze
    class Restricted < StandardError; end
    class RateLimited < StandardError; end
    class InvalidResponse < StandardError; end

    def initialize(client_id: ENV['PODETROCAR_CLIENT_ID'], client_secret: ENV['PODETROCAR_CLIENT_SECRET'])
      @client_id = client_id
      @client_secret = client_secret
    end

    def call(orders:, phone:, confirmed_customer_id: nil)
      return { state: :unconfigured } if @client_id.blank? || @client_secret.blank?
      return { state: :incomplete } if orders.empty?

      if confirmed_customer_id.nil?
        contact_numbers = Phone.checkout_numbers(phone)
        return { state: :incomplete } if contact_numbers.empty?
      else
        return { state: :incomplete } unless confirmed_customer_id.to_s.match?(%r{\Agid://shopify/Customer/[1-9]\d*\z})
        return { state: :incomplete } unless orders.all? { |order| order.dig('customer', 'id') == confirmed_customer_id }
      end

      by_id = orders.index_by { |order| order_id(order['id']) }
      return { state: :incomplete } if by_id.key?(nil) || by_id.size != orders.size
      order_numbers = orders.map { |order| number(order['name']) }
      return { state: :incomplete } if order_numbers.any?(&:empty?)

      # Uma consulta por e-mail de compra, mesmo para clientes com muitos pedidos.
      # Sem e-mail, busca pelo número e exige o telefone no retorno.
      terms = orders.map { |order| email(order['email']).presence || number(order['name']) }.uniq
      return { state: :incomplete } if terms.any?(&:blank?)

      matches = {}
      partial = false
      complete = each_request(terms) do |row|
        order = by_id[order_id(row['order_id'])]
        unless order
          # A busca parcial também retorna compras alheias. Um número igual
          # com ID ausente ou diferente exige conferência, nunca associação.
          partial = true if order_numbers.include?(number(row['order_number']))
          next
        end

        unless row['platform'] == 'shopify' && verified?(row, order, contact_numbers) &&
               (OPEN.include?(row['status']) || CLOSED.include?(row['status']))
          partial = true
          next
        end

        id = row.fetch('id').presence || raise(InvalidResponse)
        matches[id] ||= row
      end

      sorted = matches.values.sort_by { |row| Time.iso8601(row.fetch('created_at')) }.reverse
      active, history = sorted.partition { |row| OPEN.include?(row['status']) }
      { items: active.map { |row| summary(row) }, history: history.map { |row| summary(row) },
        partial: partial || !complete }
    rescue Restricted
      { state: :restricted }
    rescue RateLimited
      { state: :rate_limited }
    rescue StandardError
      # Exceções HTTP podem conter a busca, a resposta ou cabeçalhos.
      { state: :error }
    end

    private

    def order_id(value)
      value.to_s[%r{\A(?:gid://shopify/Order/)?([1-9]\d*)\z}, 1]
    end

    def number(value) = value.to_s.strip.delete_prefix('#')
    def email(value) = value.to_s.strip.downcase

    def verified?(row, order, contact_numbers)
      return false unless number(row['order_number']) == number(order['name'])

      customer = row['customer']
      return false unless customer.is_a?(Hash)

      expected = email(order['email'])
      return false if expected.present? && email(customer['email']) != expected
      return expected.present? if customer['phone'].blank?

      actual = Phone.checkout_numbers(customer['phone'])
      return contact_numbers.intersect?(actual) if contact_numbers

      # Na confirmação manual só valem os telefones desta compra. Sem e-mail
      # para confirmar, telefones divergentes deixam a troca ambígua.
      phones = [order['phone'], order.dig('billingAddress', 'phone'), order.dig('shippingAddress', 'phone')].compact_blank
      return expected.present? if phones.empty?

      matches = phones.map { |phone| Phone.checkout_numbers(phone).intersect?(actual) }
      expected.empty? ? matches.all? : matches.any?
    end

    def each_request(terms)
      remaining = MAX_PAGES
      terms.each do |term|
        page = 1
        seen = {}
        loop do
          return false if remaining.zero?

          response = fetch_page(term, page)
          remaining -= 1
          meta = response.fetch('meta')
          rows = response.fetch('data')
          total = meta.fetch('total_count')
          pages = meta.fetch('total_pages')
          raise InvalidResponse unless rows.is_a?(Array) && meta['page'] == page && meta['per_page'] == PER_PAGE
          raise InvalidResponse unless total.is_a?(Integer) && total >= 0 && pages.is_a?(Integer) && pages >= 0

          rows.each do |row|
            seen[row.fetch('id')] = true
            yield row
          end
          # Uma página truncada ou alterada durante a consulta não confirma ausência.
          if page >= pages
            return false unless seen.size == total && (total.zero? || pages == total.fdiv(PER_PAGE).ceil)
            break
          end
          return false unless rows.size == PER_PAGE
          page += 1
        end
      end
      true
    end

    def fetch_page(term, page)
      uri = URI::HTTPS.build(host: HOST, path: '/api/v1/exchange_requests',
                             query: URI.encode_www_form(q: term, page: page, per_page: PER_PAGE))
      request = Net::HTTP::Get.new(uri)
      request['Accept'] = 'application/json'
      request.basic_auth(@client_id, @client_secret)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = 2
      http.read_timeout = 3
      http.max_retries = 0
      response = http.request(request)
      case response.code.to_i
      when 200 then JSON.parse(response.body)
      when 401, 403 then raise Restricted
      when 429 then raise RateLimited
      else raise InvalidResponse
      end
    end

    def panel_url(value)
      uri = URI.parse(value.to_s)
      return unless uri.is_a?(URI::HTTPS) && uri.host == HOST && uri.port == 443 && !uri.userinfo
      return if uri.path.blank? || uri.path == '/' || value.include?('\\') || uri.query || uri.fragment

      uri.to_s
    rescue URI::InvalidURIError
      nil
    end

    # Nunca repassar o objeto customer, observações, documentos ou a resposta bruta.
    def summary(row)
      coupon = row['coupon']
      {
        protocol: row['protocol'], order: row['order_number'], created_at: row['created_at'],
        kind: row['kind'], status: row['status'], status_label: row['status_label'],
        return_mode: row['return_mode'], tracking: row['return_tracking_code'],
        panel_url: panel_url(row['panel_url']),
        coupon: coupon && { code: coupon['code'], amount: coupon['amount'], expires_at: coupon['expires_at'] }.compact,
        refunds: Array(row['refunds']).map do |refund|
          { status: refund['status'], mode: refund['mode'], amount: refund['amount'] }.compact
        end,
        products: Array(row['items']).map do |item|
          { name: item['product_name'], variant: item['variant_title'], quantity: item['quantity'] }.compact
        end
      }.compact
    end
  end
end
