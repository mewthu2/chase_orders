# Só no worker dedicado. O heartbeat não faz consultas ao MySQL. Uma chave
# com expiração coordena réplicas e permite recuperar uma rodada perdida.
Sidekiq.configure_server do |config|
  config.on(:startup) do
    Whatsapp::AutoCloseJob.queue_adapter = :sidekiq if config.queues.include?('whatsapp') && Rails.env.test?
  end

  config.on(:beat) do
    next unless config.queues.include?('whatsapp')
    next unless Rails.env.production? || (Rails.env.test? && ENV['WHATSAPP_AUTO_CLOSE_TEST'] == '1')
    next if ENV['WHATSAPP_AUTO_CLOSE_ENABLED'] == 'false'

    claimed = config.redis do |redis|
      redis.call('SET', "honey:#{Rails.env}:whatsapp:auto_close", '1', 'NX', 'EX', 60)
    end
    Whatsapp::AutoCloseJob.perform_later if claimed
  rescue StandardError => error
    Rails.logger.error "[Whatsapp::AutoClose] enqueue error=#{error.class.name}"
  end
end
