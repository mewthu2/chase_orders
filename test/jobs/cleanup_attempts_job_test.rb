require 'test_helper'

class CleanupAttemptsJobTest < ActiveJob::TestCase
  WAITING = "Pedido indispon\u00edvel para\u00a0faturamento ou j\u00e1 faturado".freeze

  def attempt(kind, status, order:, at:, **attrs)
    Attempt.create!({ kinds: kind, status: status, tiny_order_id: order, order_correios_id: order, created_at: at }.merge(attrs))
  end

  def kept?(record) = Attempt.exists?(record.id)

  setup do
    Attempt.delete_all
    @old_store = SingleRun.store
    SingleRun.store = Class.new { def read(_) = raise('sem redis') }.new
  end

  teardown { SingleRun.store = @old_store }

  test 'apaga falhas antigas, inclusive sem status, e guarda as recentes e os sucessos' do
    old = [:error, :fail, :processing, nil].map { |s| attempt(:create_correios_order, s, order: 1, at: 8.days.ago) }
    recent = [:error, nil].map { |s| attempt(:create_correios_order, s, order: 1, at: 6.days.ago) }
    success = [attempt(:create_correios_order, :success, order: 1, at: 1.year.ago), attempt(:emission_invoice, :success, order: 1, at: 1.year.ago)]
    CleanupAttemptsJob.perform_now
    assert old.none? { |a| kept?(a) }
    assert (recent + success).all? { |a| kept?(a) }
  end

  test 'do XML repetido fica so o ultimo sucesso de cada pedido' do
    repeated = [30, 20].map { |d| attempt(:send_xml, :success, order: 1, at: d.days.ago) }
    last = attempt(:send_xml, :success, order: 1, at: 10.days.ago)
    only = attempt(:send_xml, :success, order: 2, at: 1.year.ago)
    no_order = 2.times.map { attempt(:send_xml, :success, order: nil, at: 1.year.ago) }
    CleanupAttemptsJob.perform_now
    assert repeated.none? { |a| kept?(a) }
    assert [last, only, *no_order].all? { |a| kept?(a) }
  end

  test 'da espera do Correios fica a ultima de cada pedido; outro erro e o ultimo dia ficam' do
    repeated = attempt(:send_xml, :error, order: 1, at: 3.days.ago, message: WAITING)
    other = attempt(:send_xml, :error, order: 1, at: 3.days.ago, message: 'XML inválido')
    today = 2.times.map { attempt(:send_xml, :error, order: 1, at: 1.hour.ago, message: WAITING) }
    last = attempt(:send_xml, :error, order: 2, at: 3.days.ago, message: WAITING)
    CleanupAttemptsJob.perform_now
    assert_not kept?(repeated)
    assert [other, *today, last].all? { |a| kept?(a) }
  end

  test 'sem tempo para tudo, continua depois' do
    attempt(:send_xml, :error, order: 1, at: 8.days.ago)
    job = CleanupAttemptsJob.new
    clock = [0, 10_000]
    job.define_singleton_method(:monotonic) { clock.size > 1 ? clock.shift : clock.first }
    assert_enqueued_with(job: CleanupAttemptsJob) { job.perform_now }
    assert_no_enqueued_jobs(only: CleanupAttemptsJob) { CleanupAttemptsJob.perform_now }
  end

  test 'se quebrar, avisa a equipe' do
    job = CleanupAttemptsJob.new
    job.define_singleton_method(:delete_old_failures) { raise 'banco fora' }
    assert_raises(RuntimeError) { job.perform_now }
    assert AiFix.exists?(status: 'falhou', subject: 'Limpeza das tentativas antigas')
  end
end
