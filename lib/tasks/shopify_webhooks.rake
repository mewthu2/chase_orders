namespace :shopify_webhooks do
  desc 'Mostra a fila de webhooks da Shopify sem imprimir dados pessoais'
  task status: :environment do
    events = ShopifyWebhookEvent
    puts "Ativo: #{events.enabled?} | última entrada: #{events.maximum(:created_at) || '-'}"
    puts "Pendentes: #{events.pending.count} | mais antiga: #{events.pending.minimum(:created_at) || '-'}"
    puts "Processados por tópico: #{events.where.not(processed_at: nil).group(:topic).count}"
    puts "Cadastros pendentes de reparo: #{Order.where(shopify_customer_repair_pending: true).count}"
    puts "Esperando cota da Shopify: #{events.pending.where(error_code: 'ShopifyRateLimited').count}"
    puts "Vendas Tiny a confirmar: #{Attempt.where(kinds: :transfer_tiny_to_shopify_order, status: :processing, classification: 'verify_shopify_order').count}"
    ShopifyReconciliationCursor.order(:resource).each do |cursor|
      puts "#{cursor.resource} | última janela concluída: #{cursor.completed_at || '-'} | em andamento até: #{cursor.window_end || '-'}"
    end
    failures = events.where.not(failed_at: nil)
    puts "Falhas finais: #{failures.count} (até 20 mais recentes)"
    failures.order(failed_at: :desc).limit(20).pluck(:id, :topic, :attempts, :error_code, :failed_at).each do |row|
      puts row.join(' | ')
    end
  end

  desc 'Reenfileira até 200 eventos com prazo vencido há pelo menos dois minutos'
  task recover: :environment do
    abort 'Webhooks desativados.' unless ShopifyWebhookEvent.enabled?
    puts "Eventos reenfileirados: #{ShopifyWebhookEvent.recover!}"
  end

  desc 'Reabre uma falha final pelo ID interno do evento'
  task retry_failed: :environment do
    abort 'Webhooks desativados.' unless ShopifyWebhookEvent.enabled?
    id = ENV['EVENT_ID'].to_s
    abort 'Informe EVENT_ID numérico.' unless /\A[1-9]\d*\z/.match?(id)
    event = ShopifyWebhookEvent.find(id)
    abort 'Evento reaberto, aguardando recuperação da fila.' unless event.retry_failed!
    puts "Evento #{id} reenfileirado."
  end
end
