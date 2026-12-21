namespace :shopify_webhooks do
  desc 'Confere as assinaturas Shopify deste app; APPLY=true cria somente as ausentes'
  task subscriptions: :environment do
    apply = ENV['APPLY'] == 'true'
    result = Shopify::WebhookSubscriptions.new.call(apply: apply)
    puts(apply ? 'Aplicação solicitada.' : 'Simulação: nenhuma assinatura será alterada.')
    { existing: 'Já configuradas', missing: 'Ausentes', conflicts: 'Conflitos (callback ou payload)', created: 'Criadas e relidas' }.each do |key, label|
      puts "#{label}: #{result[key].presence&.join(', ') || 'nenhuma'}"
    end
    puts 'A consulta cobre somente as assinaturas deste app criadas pela API. Confira separadamente assinaturas definidas em TOML ou por outros apps.'
    abort 'Aplicação bloqueada por conflitos. Revise as assinaturas existentes; nenhuma foi alterada.' if result[:blocked]
  rescue Shopify::WebhookSubscriptions::Error => error
    abort error.message
  end
end
