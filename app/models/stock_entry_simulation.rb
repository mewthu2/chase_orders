# Marca somente a conferência da prévia. Não confirma o recebimento nem altera o produto.
class StockEntrySimulation < ApplicationRecord
  belongs_to :stock_entry
  belongs_to :user, optional: true
end
