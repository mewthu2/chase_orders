# frozen_string_literal: true

module Whatsapp
  # A busca da Martz é textual. O ID do pedido na integração e o número da
  # compra identificam a titular, nunca o nome ou o prefixo do cupom.
  class MartzBonuses
    EMAIL = /\A[\w.+-]+@[\w.-]+\z/

    def initialize(coupons, client: MartzClient.new)
      @coupons = coupons
      @client = client
    end

    def call(gid:, orders:, profile: nil)
      return { state: :unconfigured } unless @client.configured?
      unless gid.present? && orders.all? { |o| o.dig('customer', 'id') == gid } && (!profile || profile['id'] == gid)
        return { state: :ambiguous }
      end

      owner = identify_customer(orders.first, profile)
      return { state: :not_found } unless owner

      # A presença de only_canceled, mesmo falso, pode excluir os bônus vigentes.
      # Cada bônus passa pela verificação local de cancelamento.
      rows = @client.list('bonus', customer_id: owner, used: false, expired: false)
      return { state: :ambiguous } unless rows.all? { |row| row.dig('customer', 'id').to_s == owner }

      active = rows.select { |row| active?(row) }
      by_code = active.group_by { |row| row.fetch('code').strip.upcase }
      # Dois bônus com o mesmo código não são uma atribuição inequívoca.
      unique = by_code.select { |code, records| code.present? && records.one? }
      items = @coupons.verified_bonuses(gid, unique.keys).map do |coupon|
        bonus = unique.fetch(coupon[:codigo].strip.upcase).first
        expires = [bonus['expires_at'], coupon[:validade]].compact.min_by { |date| Time.iso8601(date) }
        coupon.merge(origem: 'Martz', gerado_em: bonus['created_at'], validade: expires).compact
      end
      items.sort_by! { |item| Time.iso8601(item[:gerado_em]) }.reverse!
      { items: items, partial: items.length != active.length }
    rescue MartzClient::Error => e
      { state: e.state }
    rescue ShopifyContext::Denied
      { state: :shopify_restricted }
    rescue KeyError, ArgumentError, TypeError
      { state: :incomplete }
    end

    private

    def customer_by_email(email)
      matches = @client.list('customers', search: email).select { |c| c['email'].to_s.strip.casecmp?(email) }
      return if matches.empty?
      raise MartzClient::Error, :ambiguous unless matches.one?

      matches.first
    end

    def customer_from_order(order, candidate)
      return unless order
      id = order['id'].to_s[%r{\Agid://shopify/Order/([1-9]\d*)\z}, 1]
      number = order['name'].to_s.delete_prefix('#')
      return unless id && number.present?

      # A pesquisa geral por ID pode exceder o prazo do painel. O cadastro
      # restringe a busca, mas ainda exigimos a mesma compra na Shopify.
      filters = candidate ? { customer_id: candidate.fetch('id') } : { search: id }
      rows = @client.list('orders', **filters)
      if candidate && rows.any? { |row| row.dig('customer', 'id').to_s != candidate['id'].to_s }
        raise MartzClient::Error, :ambiguous
      end
      matches = rows.select do |row|
        same_id = row['integration_id'].to_s.delete_prefix('gid://shopify/Order/') == id
        if candidate && !same_id && row['integration_name'].to_s.casecmp?('shopify') &&
           row['order_number'].to_s.delete_prefix('#') == number
          raise MartzClient::Error, :ambiguous
        end
        same_id
      end
      return if matches.empty?
      raise MartzClient::Error, :ambiguous unless matches.one?

      row = matches.first
      email = row.dig('customer', 'email').to_s.strip
      if !row['integration_name'].to_s.casecmp?('shopify') || row['order_number'].to_s.delete_prefix('#') != number ||
         (email.present? && order['email'].present? && !email.casecmp?(order['email'].strip))
        raise MartzClient::Error, :ambiguous
      end
      row.dig('customer', 'id').to_s.presence || raise(MartzClient::Error, :incomplete)
    end

    def identify_customer(order, profile)
      order_email = order&.dig('email').to_s.strip
      candidate = customer_by_email(order_email) if order_email.match?(EMAIL)
      owner = customer_from_order(order, candidate)
      return owner if owner

      # Sem a compra na Martz, exija e-mail e telefone do mesmo registro Shopify.
      email = profile&.dig('defaultEmailAddress', 'emailAddress').to_s.strip
      numbers = Phone.checkout_numbers(profile&.dig('defaultPhoneNumber', 'phoneNumber'))
      if (email.blank? || numbers.empty?) && order
        email = order_email
        phones = [order['phone'], order.dig('billingAddress', 'phone'), order.dig('shippingAddress', 'phone')].compact_blank
        numbers = phones.map { |phone| Phone.checkout_numbers(phone) }.reduce(:&) || []
      end
      raise MartzClient::Error, :incomplete unless email.match?(EMAIL) && numbers.any?

      customer = email.casecmp?(order_email) ? candidate : customer_by_email(email)
      return unless customer

      country = customer['phone_country_code'].to_s.delete_prefix('+')
      actual = Phone.checkout_numbers(customer['phone'])
      unless actual.intersect?(numbers) && (country.empty? || actual.any? { |n| n.start_with?(country) })
        raise MartzClient::Error, :ambiguous
      end
      customer.fetch('id').to_s
    end

    def active?(row)
      return false if row.fetch('used_at') || row['used_order_id'] || row.fetch('canceled_at') || row.fetch('deleted_at')
      return false if Time.iso8601(row.fetch('created_at')).future?

      expiry = row.fetch('expires_at')
      expiry.nil? || Time.iso8601(expiry) > Time.current
    end
  end
end
