class UpdateShopifyStockFromCorreiosBatchJob < ActiveJob::Base
  queue_as :stock_sync
  MAX_STORED_ERRORS = 50
  MAX_ERROR_LENGTH = 500
  MAX_MESSAGE_LENGTH = 1_000

  def perform(attempt_id, product_ids, batch_index, total_batches)
    @attempt = Attempt.find(attempt_id)
    @batch_index = batch_index
    @total_batches = total_batches
    @stats = {
      success: 0,
      failed: 0,
      removed: 0,
      errors: [],
      omitted_errors: 0
    }

    return if batch_already_completed?

    puts "Iniciando lote #{@batch_index}/#{@total_batches} com #{product_ids.size} produto(s)."

    @session = ShopifyAPI::Auth::Session.new(
      shop: 'chasebrasil.myshopify.com',
      access_token: ENV.fetch('CHASE_ORDERS_TOKEN')
    )

    @shopify_client = ShopifyAPI::Clients::Graphql::Admin.new(session: @session)
    @location_id = ENV.fetch('LOCATION_LOG')

    Product.where(id: product_ids).find_each.with_index(1) do |product, index|
      update_product_stock(product, index, product_ids.size)
    end

    finish_batch!

    puts "Lote #{@batch_index}/#{@total_batches} finalizado. Sucesso: #{@stats[:success]}, falhas: #{@stats[:failed]}."
  rescue StandardError => e
    error_message = "Erro fatal no lote #{@batch_index}/#{@total_batches}: #{e.class}: #{e.message}"
    puts error_message

    record_error(error_message)
    StockSyncFailure.record!(@attempt, nil, 'lote', "Lote #{@batch_index}/#{@total_batches} parou: #{e.class}: #{e.message}") if @attempt
    finish_batch!

    nil
  end

  private

  def update_product_stock(product, current_index, total)
    puts "[Lote #{@batch_index}/#{@total_batches}] [#{current_index}/#{total}] Processando produto: #{product.sku}"

    begin
      correios_response = Correios::Orders.get_stock(product.sku)

      unless correios_response.success?
        error_msg = "Erro ao consultar estoque do produto #{product.sku}: #{correios_response.code}"
        puts error_msg

        @stats[:failed] += 1
        record_error(error_msg)
        StockSyncFailure.record!(@attempt, product, 'correios', "Correios respondeu #{correios_response.code}: #{correios_response.body.to_s.squish.truncate(300)}")

        return
      end

      stock_data = JSON.parse(correios_response.body)
      available_stock = stock_data['disponivel'].to_i - reserved_ahead_of_b2c_orders(product.sku)
      available_stock = 0 if available_stock.negative?

      puts "Estoque disponível nos Correios para #{product.sku}: #{available_stock}"

      case update_shopify_inventory(product, available_stock)
      when true then @stats[:success] += 1
      when nil then @stats[:removed] += 1
      else @stats[:failed] += 1
      end
    rescue JSON::ParserError => e
      error_msg = "Erro ao parsear resposta dos Correios para #{product.sku}: #{e.message}"
      puts error_msg

      @stats[:failed] += 1
      record_error(error_msg)
      StockSyncFailure.record!(@attempt, product, 'correios', "Resposta do Correios ilegível: #{e.message}")
    rescue StandardError => e
      error_msg = "Erro ao processar produto #{product.sku}: #{e.message}"
      puts error_msg

      @stats[:failed] += 1
      record_error(error_msg)
      StockSyncFailure.record!(@attempt, product, 'correios', e.message)
    end
  end

  # Pedido B2C ignora as reservas abaixo dele na escadinha; só desconta o que estiver no mesmo degrau ou acima.
  def reserved_ahead_of_b2c_orders(sku)
    @sources_ahead ||= StockReservationPriority.ahead_of('b2c_orders')
    return 0 if @sources_ahead.empty?

    StockReservation.b2c.where(sku: sku.to_s.strip.upcase, source: @sources_ahead).sum(:quantity).ceil
  end

  def update_shopify_inventory(product, quantity)
    begin
      begin
        update_inventory_quantity(product, quantity)
      rescue StandardError => e
        raise unless e.message.include?(MISSING_ITEM_ERROR)

        # O item de estoque gravado no Honey não existe mais na Shopify: procura a variante pelo SKU.
        case relink_or_drop(product)
        when :relinked then update_inventory_quantity(product, quantity)
        when :removed then return nil
        else raise
        end
      end

      puts "Estoque atualizado com sucesso para #{product.sku}: #{quantity} unidades"
      true
    rescue ShopifyAPI::Errors::HttpResponseError => e
      error_msg = "Erro da API Shopify para produto #{product.sku}: #{e.message}"
      puts error_msg

      record_error(error_msg)
      StockSyncFailure.record!(@attempt, product, 'shopify', e.message)
      false
    rescue StandardError => e
      error_msg = "Erro ao atualizar Shopify para produto #{product.sku}: #{e.message}"
      puts error_msg

      record_error(error_msg)
      StockSyncFailure.record!(@attempt, product, 'shopify', e.message)
      false
    end
  end

  def update_inventory_quantity(product, quantity)
    mutation = <<~GRAPHQL
      mutation inventorySetOnHandQuantities($input: InventorySetOnHandQuantitiesInput!) {
        inventorySetOnHandQuantities(input: $input) {
          inventoryAdjustmentGroup {
            id
            createdAt
            reason
          }
          userErrors {
            field
            message
          }
        }
      }
    GRAPHQL

    input = {
      reason: 'correction',
      setQuantities: [
        {
          inventoryItemId: shopify_inventory_item_gid(product.shopify_inventory_item_id),
          locationId: shopify_location_gid(@location_id),
          quantity: quantity
        }
      ]
    }

    response = @shopify_client.query(query: mutation, variables: { input: input })

    user_errors = response.body.dig('data', 'inventorySetOnHandQuantities', 'userErrors') || []

    if response.body['errors'] || user_errors.any?
      error_msg = response.body['errors'] || user_errors
      raise StandardError, "Erro GraphQL: #{compact_graphql_error(error_msg)}"
    end

    update_local_stock_record(product, quantity)
  end

  MISSING_ITEM_ERROR = 'The specified inventory item could not be found'

  # Produto apagado (ou recadastrado) na Shopify. Se o SKU ainda existe lá com outro item de estoque, o Honey
  # passa a usar o novo e tenta de novo (:relinked). Se nenhuma variante tem o SKU, o produto sai das próximas
  # sincronizações: o vínculo com a variante é limpo e a rodada registra "Não existe na Shopify" (:removed),
  # em vez de repetir a mesma falha a cada hora. Na dúvida (consulta falhou), mantém tudo e conta como falha.
  def relink_or_drop(product)
    response = @shopify_client.query(
      query: 'query($q: String!) { productVariants(first: 5, query: $q) { nodes { id sku inventoryItem { id } product { id } } } }',
      variables: { q: "sku:\"#{product.sku.to_s.gsub('"', '')}\"" }
    )
    return :unknown if response.body['errors']

    variant = Array(response.body.dig('data', 'productVariants', 'nodes')).find { |node| node['sku'].to_s.strip.casecmp?(product.sku.to_s.strip) }
    if variant
      new_item = variant.dig('inventoryItem', 'id').to_s.split('/').last
      return :unknown if new_item.blank? || new_item == product.shopify_inventory_item_id.to_s

      product.update_columns(shopify_inventory_item_id: new_item, shopify_variant_id: variant['id'].to_s.split('/').last,
                             shopify_product_id: variant.dig('product', 'id').to_s.split('/').last, updated_at: Time.current)
      puts "#{product.sku}: item de estoque trocado na Shopify, vínculo atualizado para #{new_item}."
      :relinked
    else
      StockSyncFailure.record!(@attempt, product, 'removido',
                               "Não existe mais na Shopify (nenhuma variante com este SKU; item de estoque #{product.shopify_inventory_item_id} apagado). Saiu das próximas sincronizações.")
      product.update_columns(shopify_inventory_item_id: nil, shopify_variant_id: nil, updated_at: Time.current)
      puts "#{product.sku}: não existe mais na Shopify; tirado das próximas sincronizações."
      :removed
    end
  rescue StandardError => e
    puts "#{product.sku}: não foi possível procurar o SKU na Shopify (#{e.message})."
    :unknown
  end

  def update_local_stock_record(product, quantity)
    product.update(stock_correios: quantity) if product.respond_to?(:stock_correios)
  end

  def finish_batch!
    @attempt.with_lock do
      payload = current_attempt_payload

      payload['completed_batch_indexes'] ||= []
      payload['errors'] ||= []
      payload['omitted_errors'] ||= 0

      return if payload['completed_batch_indexes'].include?(@batch_index)

      payload['success'] = payload['success'].to_i + @stats[:success].to_i
      payload['failed'] = payload['failed'].to_i + @stats[:failed].to_i
      payload['removed'] = payload['removed'].to_i + @stats[:removed].to_i
      payload['processed_batches'] = payload['processed_batches'].to_i + 1
      payload['completed_batch_indexes'] << @batch_index

      @stats[:errors].each do |error|
        if payload['errors'].size < MAX_STORED_ERRORS
          payload['errors'] << error
        else
          payload['omitted_errors'] = payload['omitted_errors'].to_i + 1
        end
      end

      payload['omitted_errors'] = payload['omitted_errors'].to_i + @stats[:omitted_errors].to_i

      if payload['processed_batches'].to_i >= payload['total_batches'].to_i
        removed_text = payload['removed'].to_i.positive? ? " #{payload['removed']} não existem mais na Shopify e saíram das próximas rodadas." : ''
        final_message = if payload['failed'].to_i.positive?
                          "Sincronização concluída com erros: #{payload['success']}/#{payload['total']} produtos atualizados. #{payload['failed']} falharam.#{removed_text}"
                        else
                          "Sincronização concluída! #{payload['success']}/#{payload['total']} produtos atualizados com sucesso.#{removed_text}"
                        end

        @attempt.update!(
          status: :success,
          message: final_message,
          params: safe_json(payload)
        )
      else
        @attempt.update!(
          status: :processing,
          message: "Sincronização em andamento: #{payload['processed_batches']}/#{payload['total_batches']} lote(s) concluído(s).",
          params: safe_json(payload)
        )
      end
    end
  rescue ActiveRecord::ValueTooLong => e
    puts "Erro ao salvar params do Attempt: #{e.message}"

    @attempt.reload
    @attempt.update!(
      message: "Sincronização em andamento. Lote #{@batch_index}/#{@total_batches} finalizado, mas params ficou grande demais."
    )
  end

  def batch_already_completed?
    payload = current_attempt_payload
    completed = payload['completed_batch_indexes'] || []

    completed.include?(@batch_index)
  end

  def current_attempt_payload
    JSON.parse(@attempt.params.presence || '{}')
  rescue JSON::ParserError
    {}
  end

  def safe_json(payload)
    payload['errors'] = Array(payload['errors']).first(MAX_STORED_ERRORS)
    payload.to_json
  end

  def record_error(message)
    @stats[:errors] ||= []
    @stats[:omitted_errors] ||= 0

    if @stats[:errors].size < MAX_STORED_ERRORS
      @stats[:errors] << truncate(message.to_s, MAX_ERROR_LENGTH)
    else
      @stats[:omitted_errors] += 1
    end
  end

  def compact_graphql_error(error)
    truncate(error.to_s, MAX_ERROR_LENGTH)
  end

  def shopify_inventory_item_gid(value)
    value = value.to_s.strip

    return value if value.start_with?('gid://shopify/InventoryItem/')

    "gid://shopify/InventoryItem/#{value}"
  end

  def shopify_location_gid(value)
    value = value.to_s.strip

    return value if value.start_with?('gid://shopify/Location/')

    "gid://shopify/Location/#{value}"
  end

  def truncate(value, max_length)
    value = value.to_s

    return value if value.length <= max_length

    "#{value[0, max_length]}..."
  end
end