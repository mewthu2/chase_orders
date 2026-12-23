require 'test_helper'
require 'minitest/mock'

# O agente roda sempre: agendamento, horário da última varredura, aviso de falha e trava com a rotina de endereços.
class AiDoctorJobTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  class FakeRedis
    def initialize = @data = {}
    def get(key) = @data[key]
    def del(key) = @data.delete(key)

    def set(key, value, nx: false, ex: nil)
      return false if nx && @data.key?(key)

      @data[key] = value
      true
    end
  end

  setup do
    @redis = $redis
    $redis = FakeRedis.new
    @env = ENV.delete('AI_DOCTOR')
    @store = SingleRun.store
    SingleRun.store = Class.new do
      def read(_) = nil
      def swap(*) = true
      def release(*) = true
      def refresh(*) = true
    end.new
  end

  teardown do
    $redis = @redis
    SingleRun.store = @store
    @env ? ENV['AI_DOCTOR'] = @env : ENV.delete('AI_DOCTOR')
  end

  test 'o batimento enfileira uma varredura por intervalo' do
    assert_enqueued_jobs(1, only: AiDoctorJob) { 3.times { AiDoctorJob.enqueue_if_due } }
  end

  test 'AI_DOCTOR=off não agenda' do
    ENV['AI_DOCTOR'] = 'off'
    assert_no_enqueued_jobs { AiDoctorJob.enqueue_if_due }
  end

  test 'guarda quando rodou' do
    Ai::Doctor.stub(:sweep!, true) { AiDoctorJob.new.perform }
    assert_in_delta Time.current, AiDoctorJob.last_run_at, 5
  end

  test 'falha avisa uma vez e some quando volta a rodar' do
    assert_difference(-> { AiFix.where(subject: AiDoctorJob::FAILURE_SUBJECT).count }, 1) do
      2.times { Ai::Doctor.stub(:sweep!, -> { raise 'caiu' }) { assert_raises(RuntimeError) { AiDoctorJob.new.perform } } }
    end
    Ai::Doctor.stub(:sweep!, true) { AiDoctorJob.new.perform }
    assert_equal 'superado', AiFix.find_by!(subject: AiDoctorJob::FAILURE_SUBJECT).status
  end

  test 'duas rotinas não tratam os mesmos pedidos ao mesmo tempo' do
    calls = 0
    nested = nil
    Ai::AddressFixer.stub(:run_pending, -> { calls += 1; nested = Ai::Doctor.sweep_orders! }) do
      Ai::CustomerContact.stub(:sweep!, nil) do
        Ai::QueueDoctor.stub(:run_pending, nil) do
          assert Ai::Doctor.sweep_orders!
          assert_equal false, nested
          assert_equal 1, calls
          assert Ai::Doctor.sweep_orders! # liberou a trava
        end
      end
    end
  end
end
