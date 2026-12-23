# O Agente de Completude roda sempre: o worker que cuida da fila do AiDoctorJob dispara a varredura a cada
# AiDoctorJob::INTERVAL, sem depender do botão nem do Heroku Scheduler. Só em produção (o Redis do .env de dev é o de lá).
Sidekiq.configure_server do |config|
  next unless Rails.env.production?

  config.on(:beat) do
    next unless config.capsules.values.any? { |capsule| capsule.queues.include?('correios_b2b') }

    Rails.application.executor.wrap { AiDoctorJob.enqueue_if_due }
  rescue StandardError => e
    Rails.logger.error "[AiDoctorJob] agendamento: #{e.class}: #{e.message}"
  end
end
