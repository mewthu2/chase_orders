# frozen_string_literal: true

module ProductCatalog
  class ShopifyGateway
    class Error < StandardError; end

    URL = 'https://chasebrasil.myshopify.com/admin/api/2026-07/graphql.json'
    READ = <<~GRAPHQL
      query CatalogVariants($ids: [ID!]!, $cost: Boolean!) {
        nodes(ids: $ids) {
          ... on ProductVariant {
            id sku price compareAtPrice
            selectedOptions { name value }
            product { id title vendor tags }
            inventoryItem { id unitCost @include(if: $cost) { amount } }
          }
        }
      }
    GRAPHQL
    PRODUCT = <<~GRAPHQL
      mutation CatalogProduct($product: ProductUpdateInput!) {
        productUpdate(product: $product) {
          product { id title vendor tags }
          userErrors { field message }
        }
      }
    GRAPHQL
    VARIANTS = <<~GRAPHQL
      mutation CatalogUpdate($id: ID!, $variants: [ProductVariantsBulkInput!]!, $cost: Boolean!) {
        productVariantsBulkUpdate(productId: $id, variants: $variants, allowPartialUpdates: false) {
          productVariants {
            id sku price compareAtPrice selectedOptions { name value }
            inventoryItem { unitCost @include(if: $cost) { amount } }
          }
          userErrors { field message }
        }
      }
    GRAPHQL

    def verify!(changes)
      ids = changes.keys.map { |p| variant_id(p) }
      raise Invalid, 'Duas linhas apontam para a mesma variante.' unless ids.uniq.size == ids.size

      nodes = execute(READ, ids: ids, cost: changes.values.any? { |fields| fields.key?('cost') }).fetch('nodes')
      @variants = nodes.compact.index_by { |v| v['id'] }
      changes.each do |product, fields|
        remote = @variants[variant_id(product)]
        unless remote && remote.dig('product', 'id') == product_id(product) &&
               remote['sku'].to_s == product.sku.to_s &&
               (product.shopify_inventory_item_id.blank? ||
                remote.dig('inventoryItem', 'id') == "gid://shopify/InventoryItem/#{product.shopify_inventory_item_id}")
          raise Invalid, "Vínculo divergente para #{product.sku.presence || product.id}. Confira os IDs e o SKU antes de editar."
        end

        values = product_values(remote.fetch('product')).merge(variant_values(remote))
        fields.each do |key, desired|
          current = values[key]
          next if same?(key, current, product[key]) || same?(key, current, desired)

          raise Invalid, "#{product.sku} · #{LABELS[key]} na Shopify agora é “#{current}”. Sincronize ou informe esse valor para conciliar."
        end
        if (fields.keys & OPTIONS).any? && OPTIONS.any? { |k| values[k].to_s != product[k].to_s }
          raise Invalid, "As opções de #{product.sku} mudaram na Shopify. Confira a variante."
        end
      end
    rescue KeyError, TypeError, NoMethodError
      raise Error, 'A Shopify não retornou os dados necessários para conferir as variantes.'
    end

    def update_shared(product, fields)
      input = fields.transform_keys('shopify_product_name' => 'title')
      input['tags'] = tags(fields['tags']) if fields.key?('tags')
      input['id'] = product_id(product)
      result = mutation(PRODUCT, 'productUpdate', product: input)['product']
      raise Error, 'A Shopify não confirmou o produto. Confira antes de repetir.' unless result && result['id'] == input['id']

      confirmed_values(product_values(result), fields)
    rescue KeyError, TypeError, NoMethodError
      raise Error, 'Resposta incompleta da Shopify. Confira o produto antes de repetir.'
    end

    def update_variants(changes)
      inputs = changes.map do |product, fields|
        input = { id: variant_id(product) }
        input[:price] = fields['price'] if fields.key?('price')
        input[:compareAtPrice] = fields['compare_at_price'] if fields.key?('compare_at_price')
        inventory = fields.slice('cost', 'sku')
        input[:inventoryItem] = inventory if inventory.any?
        if (fields.keys & OPTIONS).any?
          input[:optionValues] = @variants.fetch(input[:id]).fetch('selectedOptions').each_with_index.map do |option, i|
            { optionName: option.fetch('name'), name: fields.fetch(OPTIONS[i], option.fetch('value')) }
          end
        end
        input
      end
      result = mutation(VARIANTS, 'productVariantsBulkUpdate', id: product_id(changes.keys.first),
                        variants: inputs, cost: changes.values.any? { |fields| fields.key?('cost') })
      returned = Array(result['productVariants']).index_by { |v| v['id'] }
      changes.to_h do |product, fields|
        variant = returned[variant_id(product)]
        raise Error, 'A Shopify não confirmou todas as variantes. Confira antes de repetir.' unless variant

        [product, confirmed_values(variant_values(variant), fields)]
      end
    rescue KeyError, TypeError, NoMethodError
      raise Error, 'Resposta incompleta da Shopify. Confira as variantes antes de repetir.'
    end

    private

    def variant_id(product) = "gid://shopify/ProductVariant/#{product.shopify_variant_id}"
    def product_id(product) = "gid://shopify/Product/#{product.shopify_product_id}"
    def tags(value) = value.to_s.split(',').map(&:strip).reject(&:empty?).uniq

    def confirmed_values(returned, requested)
      requested.each do |key, value|
        next if returned.key?(key) && same?(key, returned[key], value) && returned[key].to_s.size <= 255

        raise Error, "A Shopify não confirmou o valor de #{LABELS[key]}. Confira antes de repetir."
      end
      returned.slice(*requested.keys)
    end

    def same?(key, a, b)
      return tags(a).sort == tags(b).sort if key == 'tags'
      return BigDecimal(a.to_s.tr(',', '.')) == BigDecimal(b.to_s.tr(',', '.')) if MONEY.include?(key) && a.present? && b.present?

      a.to_s == b.to_s
    rescue ArgumentError
      false
    end

    def product_values(data)
      { 'shopify_product_name' => data.fetch('title'), 'vendor' => data.fetch('vendor'),
        'tags' => data.fetch('tags').join(', ') }
    end

    def variant_values(data)
      values = { 'price' => data.fetch('price'), 'compare_at_price' => data.fetch('compareAtPrice'),
                 'sku' => data.fetch('sku'), 'cost' => data.fetch('inventoryItem')&.dig('unitCost', 'amount') }
      data.fetch('selectedOptions').each_with_index { |option, i| values[OPTIONS[i]] = option.fetch('value') }
      values
    end

    def mutation(document, key, **variables)
      payload = execute(document, **variables).fetch(key)
      errors = payload.fetch('userErrors')
      raise Error, errors.map { |e| e['message'] }.join(' · ').truncate(500) if errors.any?

      payload
    rescue KeyError, TypeError, NoMethodError
      raise Error, 'Resposta incompleta da Shopify. Confira o produto antes de repetir.'
    end

    def execute(document, **variables)
      token = ENV['BH_SHOPPING_TOKEN_APP'].presence || raise(Error, 'A integração de produtos com a Shopify não está configurada.')
      response = HTTParty.post(URL, headers: { 'X-Shopify-Access-Token' => token, 'Content-Type' => 'application/json' },
                               body: { query: document, variables: variables }.to_json, timeout: 8, follow_redirects: false)
      body = JSON.parse(response.body) if response.success?
      unless body.is_a?(Hash) && body['errors'].blank? && body['data'].is_a?(Hash)
        raise Error, 'Solicitação sem confirmação da Shopify. Confira o acesso e os dados antes de repetir.'
      end

      body['data']
    rescue JSON::ParserError, HTTParty::Error, Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError
      raise Error, 'Sem confirmação da Shopify. Confira o produto antes de repetir.'
    end
  end
end
