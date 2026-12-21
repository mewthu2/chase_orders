class StockEntryItem < ApplicationRecord
  PIECE_UNITS = %w[UN UND UNID PC PCS PÇ PÇS PECA PECAS PEÇA PEÇAS].freeze

  belongs_to :stock_entry
  has_one :catalog_link, class_name: 'StockEntryItemLink'

  def piece? = PIECE_UNITS.include?(unit.to_s.strip.upcase)
end
