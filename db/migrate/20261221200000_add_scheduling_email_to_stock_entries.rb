# E-mail de agendamento da entrada no Correios (Colocação de estoque): quando saiu e quem enviou.
class AddSchedulingEmailToStockEntries < ActiveRecord::Migration[8.1]
  def change
    add_column :stock_entries, :scheduling_emailed_at, :datetime unless column_exists?(:stock_entries, :scheduling_emailed_at)
    add_column :stock_entries, :scheduling_emailed_by_id, :bigint unless column_exists?(:stock_entries, :scheduling_emailed_by_id)
  end
end
