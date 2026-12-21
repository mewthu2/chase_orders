class StockEntryItemLink < ApplicationRecord
  belongs_to :stock_entry_item
  belongs_to :product, optional: true
  belongs_to :user, optional: true

  validates :ignored_reason, presence: true, length: { maximum: 200 }, unless: :product_id?
  validates :ignored_reason, absence: true, if: :product_id?

  def self.for_entry(entry)
    joins(:stock_entry_item).where(stock_entry_items: { stock_entry_id: entry.id })
  end
end
