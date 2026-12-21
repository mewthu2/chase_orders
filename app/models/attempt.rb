class Attempt < ApplicationRecord
  enum :status, [:fail, :error, :success, :processing]
  has_many :stock_sync_failures, dependent: :delete_all
  belongs_to :b2b_order, optional: true

  enum :kinds, [:create_correios_order, :send_xml, :emission_invoice, :get_tracking, :create_note_tiny2, :emission_invoice_tiny2, :transfer_tiny_to_shopify_order, :sync_correios_stock, :create_correios_order_tiny2, :send_xml_tiny2, :get_tracking_tiny2,
                 # Log02 com pedido do Honey (sem Tiny): b2b_order_id no lugar do tiny_order_id.
                 :create_correios_order_honey, :send_xml_honey, :get_tracking_honey]

  B2C_KINDS = %w[create_correios_order send_xml emission_invoice get_tracking].freeze
  B2B_KINDS = %w[create_correios_order_tiny2 send_xml_tiny2 emission_invoice_tiny2 get_tracking_tiny2
                 create_correios_order_honey send_xml_honey get_tracking_honey].freeze
  HONEY_KINDS = %w[create_correios_order_honey send_xml_honey get_tracking_honey].freeze
  # Conta da reserva de estoque de cada tipo de criação de pedido no Correios Log.
  RESERVATION_ACCOUNTS = { 'create_correios_order' => :b2c, 'create_correios_order_tiny2' => :b2b }.freeze

  # Callbacks
  after_commit :release_stock_reservation, on: [:create, :update]
  # Associacoes

  # Validacoes
  # A replay repairs a confirmed sale locally. Recreating a remote order
  # or deleting its receipt would bypass the duplicate-creation guard.
  def self.retrigger_shopify_order(shopify_order_id)
    remote_id = Shopify::OrderImporter.remote_id(shopify_order_id, 'Order')
    keys = Tiny::OrderCreation::STORES.index_by { |kind| "kind:#{kind}|shopify_order_id:#{remote_id}" }
    receipts = where(status: :success, requisition: Tiny::OrderImport::CREATED, tracking: keys.keys)
      .limit(2).to_a
    return unless receipts.one?

    receipt = receipts.first
    kind = keys[receipt.tracking]
    return unless kind && receipt.tiny_order_id.to_i.positive?

    Tiny::OrderImport.call(kind, { 'id' => receipt.tiny_order_id }, [])
  rescue ArgumentError
    nil
  end

  # Escopos
  add_scope :search do |value|
    where('attempts.tiny_order_id LIKE :valor OR
           attempts.order_correios_id LIKE :valor OR
           attempts.error LIKE :valor OR
           attempts.message LIKE :valor OR
           attempts.id LIKE :valor', valor: "#{value}%")
  end

  add_scope :by_shopify_order_id do |value|
    where('tracking LIKE ?', "%#{value}%")
  end
  # Metodos estaticos
  # Metodos publicos

  # Nome do cliente guardado na criação do pedido no Correios (params é o Hash#inspect dos dados
  # enviados; o destinatário da requisição pode ter sido trocado, como na transferência B2C).
  def customer_name = param_value(:nome)

  # Dados do destinatário guardados no params, para a busca do Acompanhamento.
  def customer_info
    { nome: customer_name, email: param_value(:email), documento: param_value(:cpf_cnpj), fone: param_value(:fone),
      cidade: [param_value(:cidade), param_value(:uf)].compact.join('/').presence, ecommerce: param_value(:numero_ecommerce) }
  end

  # Um campo de texto do params (Hash#inspect antigo `:chave=>"x"` ou novo `chave: "x"`).
  def param_value(key)
    quoted = params.to_s[/(?::#{key}=>|\b#{key}: )("(?:[^"\\]|\\.)*")/, 1]
    return if quoted.blank?

    quoted[1..-2].gsub(/\\([\\"#])/, '\\1').strip.presence
  end

  # Metodos GET
  # Metodos SET

  # Nota: os metodos somente utilizados em callbacks ou utilizados somente por essa
  #       propria classe deverao ser privados (remover essa anotacao)

  private

  # Pedido criado no Correios Log já está reservado no WMS: sai da reserva de estoque na hora,
  # sem esperar a próxima atualização da fila.
  def release_stock_reservation
    account = RESERVATION_ACCOUNTS[kinds]
    return unless account && tiny_order_id.present?
    return unless success? || order_correios_id.to_i.positive?

    StockReservation.where(account:, tiny_order_id: tiny_order_id.to_s).delete_all
  end
end
