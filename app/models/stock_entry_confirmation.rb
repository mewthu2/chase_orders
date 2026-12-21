class StockEntryConfirmation < ApplicationRecord
  belongs_to :stock_entry
  belongs_to :user
  has_many :product_changes, class_name: 'StockEntryProductChange', dependent: :restrict_with_exception
end
