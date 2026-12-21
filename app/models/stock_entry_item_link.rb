class StockEntryItemLink < ApplicationRecord
  belongs_to :stock_entry_item
  belongs_to :product, optional: true
  belongs_to :user, optional: true

  # Desfazer precisa sobreviver à próxima abertura, sem excluir a linha da revisão.
  enum :match_kind, { manual: 0, automatic: 1, manual_pending: 2 }

  validates :product, presence: true, if: :automatic?
  validates :product_id, absence: true, if: :manual_pending?
  validates :ignored_reason, presence: true, length: { maximum: 200 }, if: -> { manual? && !product_id? }
  validates :ignored_reason, absence: true, if: -> { product_id? || manual_pending? }

  def self.for_entry(entry)
    joins(:stock_entry_item).where(stock_entry_items: { stock_entry_id: entry.id })
  end
end
