# frozen_string_literal: true

module Shopify
  # Numeric and GraphQL IDs may coexist in historic rows. Never merge profiles
  # or infer a local owner from a phone number or a partial Shopify ID.
  module CustomerIdentity
    PREFIX = 'gid://shopify/Customer/'

    def self.forms(value)
      id = value.to_s.delete_prefix(PREFIX)
      return [] unless id.match?(/\A[1-9]\d*\z/)

      [id, "#{PREFIX}#{id}"]
    end

    def self.gid(value) = forms(value).last

    def self.same?(left, right)
      owner = gid(left)
      owner.present? && owner == gid(right)
    end

    def self.unique_local(value, scope: ::Customer.all)
      ids = forms(value)
      return if ids.empty?

      rows = scope.where(shopify_customer_id: ids).limit(2).to_a
      rows.first if rows.one? && ids.include?(rows.first.shopify_customer_id)
    end

    def self.coupon_owner(customer)
      return unless customer&.persisted?
      value = customer.shopify_customer_id
      gid(value) if unique_local(value) == customer
    end
  end
end
