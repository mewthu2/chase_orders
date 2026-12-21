# frozen_string_literal: true

require 'digest'

class ShopifyInventoryService
  def self.update_inventory(product, location, quantity)
    new.update_inventory(product, location, quantity)
  end

  def self.list_locations
    new.list_locations
  end

  def self.check_inventory_level(product, location)
    new.check_inventory_level(product, location)
  end

  def self.available_quantities(location_id, inventory_item_ids)
    new.available_quantities(location_id, inventory_item_ids)
  end

  def self.adjust_available(**args)
    new.adjust_available(**args)
  end

  def initialize
    @session = ShopifyAPI::Auth::Session.new(
      shop: 'chasebrasil.myshopify.com',
      access_token: ENV.fetch('CHASE_ORDERS_TOKEN')
    )
  end

  # A correção compara o saldo físico (on_hand). A quantidade disponível
  # pode ser zero mesmo com peças reservadas em estoque.
  CORRECTION_API_VERSION = '2026-07'.freeze
  LEVEL_QUERY = <<~GRAPHQL.freeze
    query HoneyInventoryLevel($item: ID!, $location: ID!) {
      inventoryItem(id: $item) {
        id sku tracked requiresShipping
        inventoryLevel(locationId: $location) {
          location { id name }
          quantities(names: ["on_hand", "available", "committed", "incoming"]) { name quantity }
        }
      }
    }
  GRAPHQL

  class UnconfirmedInventory < StandardError; end

  def check_inventory_level(product, location)
    return { success: false, message: 'Produto sem shopify_inventory_item_id' } unless product.shopify_inventory_item_id.present?

    location_id = get_location_id(location)
    return { success: false, message: "Location ID não encontrado para #{location}" } if location_id.blank?

    read_level(product.shopify_inventory_item_id, location_id).merge(success: true)
  rescue UnconfirmedInventory => e
    { success: false, message: e.message }
  rescue StandardError => e
    { success: false, message: "Consulta de estoque indisponível (#{e.class.name}). Tente novamente." }
  end

  def get_inventory_quantities(inventory_item_id, location_id)
    read_level(inventory_item_id, location_id).slice(:available, :on_hand, :committed, :incoming)
  end

  # Disponível ("available") de vários itens numa location do Shopify, em lote.
  # Devolve { 'inventory_item_id' => quantidade }; item sem nível nessa location não aparece,
  # e item não rastreado vem com nil. Erros de rede/API sobem para quem chamou decidir.
  def available_quantities(location_id, inventory_item_ids)
    ids = Array(inventory_item_ids).map { |id| inventory_item_numeric_id(id) }.uniq
    ids.each_slice(50).each_with_object({}) do |slice, result|
      response = rest_client.get(path: 'inventory_levels.json',
                                 query: { inventory_item_ids: slice.join(','), location_ids: location_id, limit: 250 })
      levels = response.body['inventory_levels']
      raise UnconfirmedInventory, 'Resposta de estoque incompleta.' unless levels.is_a?(Array)
      levels.each do |level|
        id = level.fetch('inventory_item_id').to_s
        value = level.fetch('available')
        unless slice.include?(id) && level['location_id'].to_s == location_id.to_s &&
               !result.key?(id) && (value.nil? || value.is_a?(Integer))
          raise UnconfirmedInventory, 'Resposta de estoque divergente.'
        end
        result[id] = value
      end
    end
  end

  ADJUST_QUANTITIES_MUTATION = <<~GRAPHQL
    mutation inventoryAdjustQuantities($input: InventoryAdjustQuantitiesInput!, $key: String!) {
      inventoryAdjustQuantities(input: $input) @idempotent(key: $key) {
        userErrors {
          field
          message
        }
        inventoryAdjustmentGroup {
          id
        }
      }
    }
  GRAPHQL

  # Ajusta (soma delta ao) disponível de vários itens numa location, deixando registro no histórico
  # do inventário do Shopify com o motivo e a referência. A operação é atômica: se um item for
  # recusado, nenhum é alterado. changes: [{ inventory_item_id:, delta: }] (delta negativo = retirada).
  # Devolve { success: true, adjustment_id: } ou { success: false, error: }.
  def adjust_available(location_id:, changes:, reason:, reference_uri:)
    variables = {
      input: {
        reason: reason,
        name: 'available',
        referenceDocumentUri: reference_uri,
        changes: changes.sort_by { |change| change[:inventory_item_id].to_s }.map do |change|
          # Debits require the observed level. Positive deltas are additive
          # returns or receipts with no pre-read and use explicit null.
          before = change[:available_before]
          raise ArgumentError if change[:delta].negative? && !before.is_a?(Integer)
          { inventoryItemId: inventory_item_gid(change[:inventory_item_id]), locationId: "gid://shopify/Location/#{location_id}",
            delta: change[:delta], changeFromQuantity: before }
        end
      }
    }

    # Derive the key from the document URI, location and exact ordered payload.
    # A changed document, split batch or new observed quantity is a new operation.
    variables[:key] = Digest::SHA256.hexdigest(JSON.generate(variables.fetch(:input)))
    body = correction_client.query(query: ADJUST_QUANTITIES_MUTATION, variables: variables).body
    payload = body.dig('data', 'inventoryAdjustQuantities')
    return uncertain_adjustment if body['errors'].present? || !payload.is_a?(Hash)

    errors = payload['userErrors']
    group = payload['inventoryAdjustmentGroup']
    if errors.is_a?(Array) && errors.any? && group.nil?
      rejected_lines = errors.all? { |error| Array(error['field']).first(2) == %w[input changes] }
      return { success: false, split: rejected_lines, error: errors.map { |error| error['message'] }.join(', ') }
    end
    return uncertain_adjustment unless errors == [] && group.is_a?(Hash) && group['id'].is_a?(String) && group['id'].present?

    { success: true, adjustment_id: group['id'] }
  rescue StandardError
    uncertain_adjustment
  end

  def uncertain_adjustment
    { success: false, uncertain: true, error: 'Ajuste não confirmado pela Shopify. Confira o histórico antes de repetir.' }
  end

  def list_locations
    query = <<~GRAPHQL
      query {
        locations(first: 20) {
          edges {
            node {
              id
              name
              address {
                city
                province
              }
            }
          }
        }
      }
    GRAPHQL

    response = graphql_client.query(query:)
    response.body.dig('data', 'locations', 'edges') || []
  rescue StandardError
    []
  end

  def update_inventory(product, location, quantity)
    return { success: false, message: 'Produto sem shopify_inventory_item_id' } unless product.shopify_inventory_item_id.present?

    location_id = get_location_id(location)
    return { success: false, message: "Location ID não encontrado para #{location}" } if location_id.blank?

    current = check_inventory_level(product, location)

    return current unless current[:success]
    return { success: false, message: "Produto #{product.sku} não está sendo rastreado na Shopify." } unless current[:tracked]
    return { success: true, message: 'Estoque já está correto na Shopify', already_correct: true } if current[:on_hand] == quantity

    update_inventory_available(product, quantity, location_id, location, current.fetch(:on_hand))

    { success: true, message: 'Estoque atualizado com sucesso na Shopify' }
  rescue UnconfirmedInventory => e
    { success: false, message: e.message }
  rescue StandardError => e
    { success: false, message: "Falha ao confirmar a correção (#{e.class.name}). Confira o saldo antes de repetir." }
  end

  private

  def correction_client
    @correction_client ||= ShopifyAPI::Clients::Graphql::Admin.new(session: @session, api_version: CORRECTION_API_VERSION)
  end

  def read_level(inventory_item_id, location_id)
    variables = { item: inventory_item_gid(inventory_item_id), location: "gid://shopify/Location/#{location_id}" }
    body = correction_client.query(query: LEVEL_QUERY, variables: variables).body
    item = body.dig('data', 'inventoryItem')
    level = item&.dig('inventoryLevel')
    unless body['errors'].blank? && item&.dig('id') == variables[:item] &&
           level&.dig('location', 'id') == variables[:location] && level['quantities'].is_a?(Array)
      raise UnconfirmedInventory, 'Não foi possível confirmar o estoque do produto nessa loja.'
    end

    quantities = level['quantities'].to_h { |row| [row['name'], row['quantity']] }
    unless %w[on_hand available].all? { |name| quantities[name].is_a?(Integer) }
      raise UnconfirmedInventory, 'Quantidade de estoque não informada pela Shopify.'
    end

    { available: quantities['available'], on_hand: quantities['on_hand'],
      committed: quantities['committed'], incoming: quantities['incoming'],
      tracked: item['tracked'], requires_shipping: item['requiresShipping'],
      location_name: level.dig('location', 'name'), sku: item['sku'] }
  end

  def graphql_client
    ShopifyAPI::Clients::Graphql::Admin.new(session: @session)
  end

  def rest_client
    ShopifyAPI::Clients::Rest::Admin.new(session: @session)
  end

  def inventory_item_gid(value)
    str = value.to_s
    return str if str.start_with?('gid://shopify/InventoryItem/')
    return "gid://shopify/InventoryItem/#{str}" if str.match?(/\A\d+\z/)
    return str if str.start_with?('gid://')

    "gid://shopify/InventoryItem/#{str}"
  end

  def inventory_item_numeric_id(value)
    str = value.to_s
    return str.split('/').last if str.start_with?('gid://')
    str
  end

  def get_location_id(location)
    Location.shopify_location_id(location) if Location::LOCATION_ENV_MAP.key?(location.to_s)
  end

  def update_inventory_available(product, quantity, location_id, location, previous_quantity)
    mutation = <<~GRAPHQL
      mutation inventorySetOnHandQuantities($input: InventorySetOnHandQuantitiesInput!, $key: String!) {
        inventorySetOnHandQuantities(input: $input) @idempotent(key: $key) {
          inventoryAdjustmentGroup { id }
          userErrors {
            field
            message
          }
        }
      }
    GRAPHQL

    variables = {
      key: SecureRandom.uuid,
      input: {
        reason: "correction",
        setQuantities: [
          {
            inventoryItemId: inventory_item_gid(product.shopify_inventory_item_id),
            locationId: "gid://shopify/Location/#{location_id}",
            quantity: quantity,
            changeFromQuantity: previous_quantity
          }
        ]
      }
    }

    body = correction_client.query(query: mutation, variables: variables).body
    payload = body.dig('data', 'inventorySetOnHandQuantities')
    errors = payload&.dig('userErrors')
    if errors.present?
      raise UnconfirmedInventory, "Correção recusada pela Shopify: #{errors.map { |error| error['message'] }.join(', ')}"
    end
    unless body['errors'].blank? && errors == [] && payload.dig('inventoryAdjustmentGroup', 'id').present?
      raise UnconfirmedInventory, 'Correção não confirmada pela Shopify. Confira o saldo antes de repetir.'
    end

    update_local_stock_record(product, location, quantity)
  end

  def update_local_stock_record(product, location, quantity)
    field = "stock_#{location}"

    if product.respond_to?(field)
      product.update!(field => quantity)
    end
  end
end
