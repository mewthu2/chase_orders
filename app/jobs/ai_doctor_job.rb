# Varredura da IA de correção (Ai::Doctor). Fila do Log02: não corre junto com a rotina do XML.
class AiDoctorJob < ActiveJob::Base
  queue_as :correios_b2b
  include SingleRun
  runs_one_at_a_time

  LAST_RUN_KEY = 'ai_doctor/last_run_at'.freeze

  def perform
    Ai::Doctor.sweep!
    Rails.cache.write(LAST_RUN_KEY, Time.current)
  end

  def self.last_run_at = Rails.cache.read(LAST_RUN_KEY)
end
