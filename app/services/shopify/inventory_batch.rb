# frozen_string_literal: true

module Shopify
  # Use existing item state as a write-ahead marker. Claim the whole document
  # while holding its lock, then release MySQL before any network operation.
  # An ambiguous reply or a crash leaves a visible, non-retryable marker.
  module InventoryBatch
    HOLD = 'Ajuste Shopify em conferência. Verifique o histórico antes de liberar um novo envio.'.freeze

    def self.held?(document)
      document.items.where(error_message: HOLD).exists?
    end

    def self.claim(document, receipt: false)
      scope = document.items.where(status: receipt ? :reserved : %i[pending failed])
      attrs = { error_message: HOLD, updated_at: Time.current }
      attrs[:status] = :failed unless receipt
      scope.update_all(attrs)
      scope = scope.includes(:location) if document.is_a?(StockWithdrawal)
      scope.includes(:product).order(:id).to_a
    end

    private

    def adjust_batch(location_id, items, &on_success)
      result = adjust(location_id, items)
      if result[:success]
        items.each { |item| on_success.call(item, result.fetch(:adjustment_id)) }
      elsif result[:split] && items.many?
        # Only an explicit validation error on input.changes can split the batch.
        items.each { |item| adjust_batch(location_id, [item], &on_success) }
      elsif !result[:uncertain]
        fail_all(items, result[:error])
      end
    rescue StandardError => error
      # Keep the marker if Shopify accepted the write and local persistence failed.
      Rails.logger.error "[Shopify] Inventory pending review: #{error.class.name}"
    end
  end
end
