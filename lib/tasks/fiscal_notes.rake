namespace :fiscal_notes do
  desc 'Busca no Tiny as notas fiscais que faltam no Honey (agendar no Heroku Scheduler uma vez por hora)'
  task sync_tiny: :environment do
    TinyNotesSyncJob.perform_later
  end
end
