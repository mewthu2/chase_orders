# Varredura da IA de correção (Ai::Doctor). Roda sozinha a cada INTERVAL, disparada pelo worker principal
# (config/initializers/ai_doctor_schedule.rb), e também pelo botão "Rodar o agente agora".
# Fila do Log02: não corre junto com a rotina do XML.
class AiDoctorJob < ActiveJob::Base
  queue_as :correios_b2b
  include SingleRun
  runs_one_at_a_time

  INTERVAL = 10.minutes
  # No Redis e não no Rails.cache: o cache fica no disco de cada servidor, e a tela não via a rodada do worker.
  LAST_RUN_KEY = 'ai_doctor:last_run_at'.freeze
  DUE_KEY = 'ai_doctor:agendada'.freeze
  FAILURE_SUBJECT = 'Varredura do agente'.freeze
  REPEAT_FAILURE_AFTER = 6.hours

  # Chamado a cada batimento do worker (~10 s): enfileira uma vez por INTERVAL, mesmo com mais de um worker.
  def self.enqueue_if_due
    return false if ENV['AI_DOCTOR'] == 'off'
    return false unless $redis.set(DUE_KEY, '1', nx: true, ex: INTERVAL.to_i)

    perform_later
    true
  end

  def self.last_run_at
    value = $redis.get(LAST_RUN_KEY)
    value && Time.zone.parse(value)
  rescue Redis::BaseError
    nil
  end

  def perform
    Ai::Doctor.sweep!
    $redis.set(LAST_RUN_KEY, Time.current.iso8601)
    AiFix.supersede!(kind: 'fila', subject: FAILURE_SUBJECT)
  rescue StandardError => e
    report_failure(e)
    raise
  end

  private

  # Avisa no sino uma vez: a varredura tenta de novo a cada INTERVAL e repetiria o aviso.
  def report_failure(error)
    return if AiFix.where(kind: 'fila', subject: FAILURE_SUBJECT, status: 'falhou').where('created_at > ?', REPEAT_FAILURE_AFTER.ago).exists?

    AiFix.log!(kind: 'fila', status: 'falhou', subject: FAILURE_SUBJECT, summary: "A varredura do agente parou: #{error.class}: #{error.message}")
  end
end
