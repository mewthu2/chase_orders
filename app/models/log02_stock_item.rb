# Saldo de um SKU no armazém do atacado (Log02), como o Correios respondeu na última atualização.
class Log02StockItem < ApplicationRecord
  belongs_to :product, optional: true

  scope :with_stock, -> { where('total > 0') }
end
