# frozen_string_literal: true

module Shopify
  class WebhookPayload
    class IncompleteSnapshot < StandardError; end

    CUSTOMER_FIELDS = (CustomerImporter::FIELDS + %w[id created_at updated_at default_address]).freeze
    COLLECTION_FIELDS = {
      'line_items' => %w[id sku price quantity current_quantity],
      'note_attributes' => %w[name value],
      'discount_codes' => %w[code],
      'fulfillments' => %w[id status shipment_status tracking_company tracking_number tracking_numbers tracking_url tracking_urls updated_at]
    }.freeze

    class << self
      # Keep only the inputs of the Honey importer, never the full checkout,
      # payment gateway response, browser information or a raw Shopify body.
      def reduce(topic, data)
        case topic
        when %r{\Acustomers/}
          customer_fields(data)
        when %r{\Aorders/}
          order_fields(data)
        when %r{\A(refunds|fulfillments)/}
          data.slice('id', 'order_id', 'updated_at')
        else
          raise ArgumentError, 'Tópico Shopify inválido'
        end
      end

      def import!(topic, data)
        if topic.start_with?('customers/')
          unless complete_customer?(data)
            latest = fetch('customer', data.fetch('id'), (CUSTOMER_FIELDS - ['name']).join(','))
            verify_version!(data, latest)
            data = latest
          end
          raise IncompleteSnapshot unless complete_customer?(data)

          return Orders.import_webhook_customer!(customer_fields(data))
        end

        # A refund or fulfillment is only a delta. Re-read that single order
        # so retries cannot add a refund twice or erase other tracking numbers.
        related = topic.start_with?('refunds/', 'fulfillments/')
        order = if related || !complete_order?(topic, data)
          fetch('order', data.fetch(related ? 'order_id' : 'id'), Orders::IMPORT_FIELDS)
        else
          data
        end
        raise IncompleteSnapshot unless complete_order?(topic, order)
        verify_version!(data, order) unless related || order.equal?(data)
        if related
          resource = Array(order[topic.split('/').first]).find { |item| item['id'].to_s == data['id'].to_s }
          raise IncompleteSnapshot unless resource
          if topic == 'fulfillments/update' && data['updated_at'].present? &&
             OrderImporter.stale?(OrderImporter.timestamp(data['updated_at']), OrderImporter.timestamp(resource['updated_at']))
            raise IncompleteSnapshot
          end
        end
        Orders.import_webhook_order!(order_fields(order))
      end

      private

      def customer_fields(data)
        customer = data.slice(*CUSTOMER_FIELDS)
        if customer['default_address']
          customer['default_address'] = customer['default_address'].slice(*CustomerImporter::ADDRESS_FIELDS)
        end
        if customer['addresses']
          customer['addresses'] = customer['addresses'].map { |address| address.slice('id', 'default', *CustomerImporter::ADDRESS_FIELDS) }
        end
        customer
      end

      def order_fields(data)
        order = data.slice(*Orders::IMPORT_FIELDS.split(','))
        order['customer'] = customer_fields(order['customer']) if order['customer']
        COLLECTION_FIELDS.each do |name, fields|
          order[name] = order[name].map { |item| item.slice(*fields) } if order[name]
        end
        if order['refunds']
          order['refunds'] = order['refunds'].map do |refund|
            transactions = Array(refund['transactions']).map { |transaction| transaction.slice('id', 'kind', 'status', 'amount') }
            { 'id' => refund['id'], 'transactions' => transactions }
          end
        end
        order
      end

      def verify_version!(notification, snapshot)
        stamp = OrderImporter.timestamp(notification['updated_at'])
        raise IncompleteSnapshot if OrderImporter.stale?(stamp, OrderImporter.timestamp(snapshot['updated_at']))
      end

      def complete_customer?(data)
        data['updated_at'].present? && CustomerImporter::FIELDS.any? { |key| data.key?(key) }
      end

      def complete_order?(topic, data)
        return false unless data['created_at'].present? && data['updated_at'].present? && data['line_items'].is_a?(Array)
        return false if topic == 'orders/cancelled' && data['cancelled_at'].blank?
        if topic == 'orders/paid'
          return false unless %w[paid partially_refunded refunded].include?(data['financial_status'])
        end

        data['line_items'].all? { |item| %w[id price quantity].all? { |key| item[key].present? } }
      end

      def fetch(resource, id, fields)
        remote_id = OrderImporter.remote_id(id, resource.capitalize)
        record = WebhookRest.get(path: "#{resource}s/#{remote_id}", query: { fields: fields }).body.fetch(resource)
        raise IncompleteSnapshot unless record.is_a?(Hash) && record['id'].to_s == remote_id

        record
      end
    end
  end
end
