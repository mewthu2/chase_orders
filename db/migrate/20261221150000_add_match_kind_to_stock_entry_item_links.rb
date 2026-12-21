class AddMatchKindToStockEntryItemLinks < ActiveRecord::Migration[8.1]
  def change
    add_column :stock_entry_item_links, :match_kind, :integer, null: false, default: 0
  end
end
