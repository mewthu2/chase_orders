require 'test_helper'
require_relative '../support/nfe_company_factory'
require Rails.root.join('db/migrate/20261222150000_add_scheduled_pis_cofins_to_operation_natures')

# Troca de alíquota com data marcada: lucro presumido até 31/12/2026 e lucro real a partir de 01/01/2027.
class OperationNaturePisCofinsChangeTest < ActiveSupport::TestCase
  include NfeCompanyFactory

  PRESUMIDO = { pis_rate: 0.65, cofins_rate: 3 }.freeze
  REAL = { next_pis_cofins_on: Date.new(2027, 1, 1), next_pis_rate: 1.65, next_cofins_rate: 7.6 }.freeze

  def setup
    @company = create_nfe_company
  end

  def rates(nature, time)
    nature.tax_rules(issued_at: time).values_at(:pis_rate, :cofins_rate).map(&:to_f)
  end

  test 'the rates change at midnight in Brasilia on the scheduled day' do
    nature = create_sale_nature(@company, PRESUMIDO.merge(REAL))
    assert_equal [0.65, 3.0], rates(nature, Time.zone.local(2026, 12, 31, 23, 59, 59))
    assert_equal [1.65, 7.6], rates(nature, Time.zone.local(2027, 1, 1))
    # Ainda é 31/12 em Brasília, mesmo já sendo 01/01 em UTC.
    assert_equal [0.65, 3.0], rates(nature, Time.utc(2027, 1, 1, 1))
  end

  test 'without a schedule the rates never change' do
    nature = create_sale_nature(@company, PRESUMIDO)
    assert_equal [0.65, 3.0], rates(nature, Time.zone.local(2030, 1, 1))
  end

  test 'the change needs the date and both rates' do
    nature = create_sale_nature(@company, PRESUMIDO)
    assert_not nature.update(next_pis_cofins_on: Date.new(2027, 1, 1), next_pis_rate: 1.65)
    assert_not nature.update(next_pis_cofins_on: nil, next_pis_rate: 1.65, next_cofins_rate: 7.6)
    assert nature.update(REAL)
    assert nature.update(next_pis_cofins_on: nil, next_pis_rate: nil, next_cofins_rate: nil)
  end

  test 'the migration fixes the taxed natures and schedules the return, without touching the others' do
    wrong = create_sale_nature(@company)
    right = create_sale_nature(@company, PRESUMIDO.merge(description: 'Substituição'))
    untaxed = create_sale_nature(@company, description: 'Remessa', pis_cst: '08', cofins_cst: '08')

    2.times { AddScheduledPisCofinsToOperationNatures.new.apply_presumed_profit }

    [wrong, right].each do |nature|
      nature.reload
      assert_equal [0.65, 3.0], rates(nature, Time.zone.local(2026, 12, 22))
      assert_equal [1.65, 7.6], rates(nature, Time.zone.local(2027, 1, 1))
    end
    untaxed.reload
    assert_equal BigDecimal('1.65'), untaxed.pis_rate
    assert_nil untaxed.next_pis_cofins_on
  end
end
