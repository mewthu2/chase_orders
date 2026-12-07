# Varredura da IA de correção (Ai::Doctor). Fila do Log02: não corre junto com a rotina do XML.
class AiDoctorJob < ActiveJob::Base
  queue_as :correios_b2b
  include SingleRun
  runs_one_at_a_time

  def perform
    Ai::Doctor.sweep!
  end
end
