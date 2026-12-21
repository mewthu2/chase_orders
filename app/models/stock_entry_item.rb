class StockEntryItem < ApplicationRecord
  belongs_to :stock_entry
  has_one :catalog_link, class_name: 'StockEntryItemLink'
end
