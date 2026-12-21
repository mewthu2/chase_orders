class OrdersUpdateJob < ApplicationJob
  include SingleRun
  # Uma rotina de cada ação por vez; o sync_single (um pedido) fica de fora.
  runs_one_at_a_time key: ->(args) { args.first[:action] },
                     if: ->(args) { args.first.is_a?(Hash) && args.first[:action].to_s != 'sync_single' }

  queue_as :default

  def perform(action:, **options)
    case action
    when 'sync_all'
      sync_all_orders(options)

    when 'sync_single'
      sync_single_order(options)

    when 'update_staff_and_payments'
      update_staff_and_payments(options)

    when 'sync_shopify_orders_routine'
      sync_shopify_orders_routine(options)

    when 'sync_customers_from_orders'
      sync_customers_from_orders(options)

    else
      Rails.logger.error "[OrdersUpdateJob] Ação desconhecida: #{action}"
    end

  rescue StandardError => e
    Rails.logger.error "[OrdersUpdateJob] Erro: #{e.message}"
    Rails.logger.error e.backtrace.join("\n")
    raise e
  end

  def sync_all_orders(options)
    limit     = options[:limit] || 250
    status    = options[:status] || 'any'
    from_date = options[:from_date]

    Rails.logger.info '[OrdersUpdateJob] Iniciando sincronização completa'

    Shopify::Orders.sync_shopify_orders_to_rails(
      limit: limit,
      status: status,
      from_date: from_date,
      time_range: :all
    )
  end

  def sync_shopify_orders_routine(options)
    ShopifyWebhookEvent.recover_safely
    ShopifyReconciliationJob.schedule_safely
    limit     = options[:limit] || 250
    status    = options[:status] || 'any'
    routine   = options[:routine] || :last_3_hours
    from_date = options[:from_date]

    Rails.logger.info "[OrdersUpdateJob] Iniciando rotina Shopify (#{routine})"

    Shopify::Orders.sync_shopify_orders_to_rails(
      limit: limit,
      status: status,
      time_range: routine,
      from_date: from_date
    )

    sync_customers_from_orders(batch_size: 50)
  end

  def sync_single_order(options)
    shopify_order_id = options[:shopify_order_id]
    raise ArgumentError, 'shopify_order_id é obrigatório' if shopify_order_id.blank?

    session = build_shopify_session

    shopify_order = ShopifyAPI::Order.find(
      session:,
      id: shopify_order_id,
      fields: Shopify::Orders::IMPORT_FIELDS
    )

    return unless shopify_order

    Shopify::Orders.create_or_update_order_from_shopify(shopify_order.as_json)
  end

  def update_staff_and_payments(options)
    shopify_order_id = options[:shopify_order_id]
    raise ArgumentError, 'shopify_order_id é obrigatório' if shopify_order_id.blank?

    Shopify::Orders.update_order_staff_and_payments(
      shopify_order_id,
      staff_id: options[:staff_id],
      staff_name: options[:staff_name],
      iglu_payments: options[:iglu_payments]
    )
  end

  def sync_customers_from_orders(options)
    batch_size = options[:batch_size] || 50

    session = build_shopify_session

    Order.where.not(shopify_order_id: nil)
         .where('customer_id IS NULL OR shopify_customer_repair_pending = ?', true)
         .find_in_batches(batch_size: batch_size) do |orders|

      orders.each do |order|
        sync_customer_for_order(order, session)

      rescue StandardError => e
        Rails.logger.error "[OrdersUpdateJob] Erro no order #{order.id}: #{e.class.name}"
      end
    end
  end

  private

  def build_shopify_session = Shopify::Orders.orders_session

  def sync_customer_for_order(order, session)
    return if order.shopify_order_id.blank?

    remote_id = Shopify::OrderImporter.remote_id(order.shopify_order_id, 'Order')
    shopify_order = ShopifyAPI::Order.find(
      session: session,
      id: remote_id,
      fields: 'id,customer'
    )

    return unless shopify_order&.customer

    shopify_customer = shopify_order.customer

    customer = Shopify::Orders.import_webhook_customer!(shopify_customer.as_json)

    # A webhook may have linked the customer while the network call was in flight.
    ShopifyImportLock.with_order(remote_id) do
      order.reload(lock: true)
      next unless Shopify::OrderImporter.remote_id(order.shopify_order_id, 'Order') == remote_id
      next if order.reconciled_into_order_id.present?
      next if order.customer_id && order.customer_id != customer.id

      order.update!(customer_id: customer.id, shopify_customer_repair_pending: false)
    end
  end
end
