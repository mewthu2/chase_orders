module Shopify
  # Shopify sends partial customer objects in several order topics. Omitted fields
  # are not deletions, and older events must never replace a newer customer snapshot.
  class CustomerImporter
    class AmbiguousIdentity < StandardError; end

    FIELDS = %w[name first_name last_name email phone currency tags orders_count total_spent verified_email tax_exempt addresses].freeze
    ADDRESS_FIELDS = %w[name company phone address1 address2 city province country zip country_code province_code].freeze

    def self.call(data)
      data = data.as_json.deep_stringify_keys
      id = OrderImporter.remote_id(data.fetch('id'), 'Customer')
      ShopifyImportLock.with_customer(id) do
        records = Customer.where(shopify_customer_id: [id, "gid://shopify/Customer/#{id}"]).order(:id).lock.to_a
        raise AmbiguousIdentity if records.many? || (records.first && !CustomerIdentity.forms(id).include?(records.first.shopify_customer_id))

        customer = records.first || Customer.new(shopify_customer_id: id)
        updated_at = OrderImporter.timestamp(data['updated_at'])
        next customer if OrderImporter.stale?(records.filter_map(&:shopify_updated_at).max, updated_at)

        assign(customer, data)
        customer.save! if customer.new_record? || customer.changed?
        customer
      end
    end

    def self.assign(customer, data)
      data = data.as_json.deep_stringify_keys
      updated_at = OrderImporter.timestamp(data['updated_at'])
      return customer if OrderImporter.stale?(customer.shopify_updated_at, updated_at)

      attributes = data.slice(*FIELDS)
      attributes['shopify_created_at'] = OrderImporter.timestamp(data['created_at']) if data.key?('created_at')
      attributes['shopify_updated_at'] = updated_at if updated_at
      if data['default_address'].is_a?(Hash)
        data['default_address'].slice(*ADDRESS_FIELDS).each { |field, value| attributes["default_address_#{field}"] = value }
      elsif data.key?('default_address') && data['default_address'].nil?
        ADDRESS_FIELDS.each { |field| attributes["default_address_#{field}"] = nil }
      end
      customer.assign_attributes(attributes)
      customer
    end
  end
end
