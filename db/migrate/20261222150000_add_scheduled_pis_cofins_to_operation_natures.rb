# Troca de alíquota de PIS/COFINS com data marcada na natureza de operação. A Chase é lucro presumido (0,65% e 3%)
# até 31/12/2026 e volta ao lucro real (1,65% e 7,6%) em 01/01/2027.
# Também corrige as naturezas tributadas que estavam com a alíquota do lucro real. Seguro para rodar a qualquer
# momento: só mexe em natureza com CST 01/02, com um desses dois pares de alíquotas e ainda sem troca marcada.
class AddScheduledPisCofinsToOperationNatures < ActiveRecord::Migration[8.1]
  class Nature < ActiveRecord::Base
    self.table_name = 'operation_natures'
  end

  PRESUMED = { pis_rate: BigDecimal('0.65'), cofins_rate: BigDecimal('3') }.freeze
  ACTUAL = { pis_rate: BigDecimal('1.65'), cofins_rate: BigDecimal('7.6') }.freeze
  ACTUAL_FROM = Date.new(2027, 1, 1)

  def up
    add_column :operation_natures, :next_pis_cofins_on, :date unless column_exists?(:operation_natures, :next_pis_cofins_on)
    add_column :operation_natures, :next_pis_rate, :decimal, precision: 6, scale: 4 unless column_exists?(:operation_natures, :next_pis_rate)
    add_column :operation_natures, :next_cofins_rate, :decimal, precision: 6, scale: 4 unless column_exists?(:operation_natures, :next_cofins_rate)

    apply_presumed_profit
  end

  def down
    remove_column :operation_natures, :next_pis_cofins_on
    remove_column :operation_natures, :next_pis_rate
    remove_column :operation_natures, :next_cofins_rate
  end

  def apply_presumed_profit
    Nature.reset_column_information
    taxed = Nature.where(pis_cst: %w[01 02], cofins_cst: %w[01 02], next_pis_cofins_on: nil)
    taxed.where(ACTUAL).or(taxed.where(PRESUMED)).update_all(
      PRESUMED.merge(next_pis_cofins_on: ACTUAL_FROM, next_pis_rate: ACTUAL[:pis_rate],
                     next_cofins_rate: ACTUAL[:cofins_rate], updated_at: Time.current)
    )
  end
end
