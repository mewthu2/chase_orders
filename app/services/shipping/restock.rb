module Shipping
  # Reposição a partir das Pendências: o produto que falta num armazém dos Correios pode estar no outro. Confere o
  # saldo livre lá (descontando as reservas, como na tela de Transferências) e gera a transferência B2B ⇄ B2C.
  #
  #   Falta no Log03 (site, b2c)    → vem do Log02: transferência B2B → B2C, que segue pela aprovação do Log02.
  #   Falta no Log02 (atacado, b2b) → vem do Log03: transferência B2C → B2B, só com as notas.
  class Restock
    DIRECTIONS = { 'b2c' => :b2b_to_b2c, 'b2b' => :b2c_to_b2b }.freeze
    WAREHOUSES = { 'b2c' => 'Log03', 'b2b' => 'Log02' }.freeze
    # Transferência recente do mesmo produto e sentido: aparece na linha, para ninguém pedir duas vezes.
    RECENT = 15.days
    MAX_SKUS = 40

    Line = Struct.new(:sku, :name, :image, :needed, :available, :error, :price, :transfer, :pending, keyword_init: true) do
      # Quanto a transferência leva: o que falta, até o saldo livre do outro armazém.
      def suggested = selectable? ? [needed, available].min : 0
      def selectable? = !error && !pending && price.present? && available.positive?
    end

    class Error < StandardError; end

    attr_reader :channel, :needs

    # needs: { 'SKU' => peças que faltam }
    def initialize(channel, needs)
      raise ArgumentError, "canal inválido: #{channel}" unless DIRECTIONS.key?(channel)

      @channel = channel
      @needs = needs.to_h.to_h { |sku, qty| [B2bStockAvailability.normalize(sku), qty.to_i] }
                    .select { |sku, qty| sku.present? && qty.positive? }.first(MAX_SKUS).to_h
    end

    def direction = DIRECTIONS.fetch(channel)
    def direction_label = B2bOrder::DIRECTION_LABELS.fetch(direction.to_s)
    def missing_at = WAREHOUSES.fetch(channel)
    def origin = WAREHOUSES.fetch(channel == 'b2c' ? 'b2b' : 'b2c')

    def lines
      @lines ||= begin
        products = Product.where(sku: needs.keys).index_by { |p| B2bStockAvailability.normalize(p.sku) }
        transfers = recent_transfers
        source = order_template.reservation_source
        account = B2bStockAvailability.account_for(source)
        sources = B2bStockAvailability.counted_sources(source)
        stocks = B2bStockAvailability.correios_stocks(needs.keys, account: account)
        needs.map do |sku, needed|
          result = B2bStockAvailability.build(sku, stocks[sku], account: account, sources: sources)
          product = products[sku]
          transfer = transfers[sku]
          Line.new(sku: product&.sku || sku, name: product&.shopify_product_name, image: product&.image_url, needed: needed,
                   available: [result.available, 0].max, error: result.error?, price: product&.b2c_transfer_price,
                   transfer: transfer, pending: transfer.present? && self.class.open?(transfer))
        end
      end
    end

    # Gera a transferência com o pedido em needs. Confere tudo de novo: a tela pode ter ficado aberta.
    def create!(user)
      raise Error, 'Escolha pelo menos um produto para transferir.' if needs.empty?

      lines.each { |line| validate!(line) }
      order = order_template
      order.user = user
      lines.each { |l| order.b2b_order_items.build(sku: l.sku, name: l.name, quantity: l.needed, price: l.price) }
      # A trava no usuário segura o clique duplo; a conferência de transferência aberta é refeita dentro dela.
      user.with_lock do
        repeated = recent_transfers.select { |_, t| self.class.open?(t) }.keys
        raise Error, "Já existe transferência aberta para #{repeated.join(', ')}." if repeated.any?

        order.save!
      end
      HoneyB2bLog.sync_reservations!
      order
    rescue ActiveRecord::RecordInvalid => e
      raise Error, e.record.errors.full_messages.to_sentence
    end

    # Ainda não terminou: a peça já foi pedida e está para chegar.
    def self.open?(order)
      return false if order.cancelado? || order.enviado?

      order.b2b_to_b2c? || !order.faturado?
    end

    private

    def order_template = B2bOrder.new(kind: :b2c_transfer, price_list: :transfer, transfer_direction: direction)

    def validate!(line)
      raise Error, "#{line.sku}: já está na transferência ##{line.transfer.id}." if line.pending
      raise Error, "#{line.sku}: o Correios não respondeu o saldo do #{origin}. Tente de novo." if line.error
      raise Error, "#{line.sku}: sem custo no cadastro de produtos, não dá para calcular o valor da nota." if line.price.blank?
      raise Error, "#{line.sku}: pedido #{line.needed}, disponível #{line.available} no #{origin}." if line.needed > line.available
    end

    # A transferência mais nova de cada SKU neste sentido.
    def recent_transfers
      B2bOrder.b2c_transfer.where(transfer_direction: direction).where.not(status: :cancelado).where('b2b_orders.created_at > ?', RECENT.ago)
              .joins(:b2b_order_items).where(b2b_order_items: { sku: needs.keys }).order(:id)
              .pluck('b2b_order_items.sku', 'b2b_orders.id').to_h { |sku, id| [B2bStockAvailability.normalize(sku), id] }
              .then { |ids| orders = B2bOrder.where(id: ids.values).index_by(&:id); ids.transform_values { |id| orders[id] } }
    end
  end
end
