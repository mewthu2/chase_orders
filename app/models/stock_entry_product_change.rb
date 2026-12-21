# Uma linha por variante conferida, inclusive quando o custo é igual ou há compra mais recente.
class StockEntryProductChange < ApplicationRecord
  belongs_to :stock_entry_confirmation
  belongs_to :product
  belongs_to :newer_entry, class_name: 'StockEntry', optional: true
end
