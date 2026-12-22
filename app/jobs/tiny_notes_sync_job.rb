# Busca no Tiny as notas que faltam para Todas as Notas Fiscais (Finance::TinyNotesSync). A carga inicial leva horas;
# por isso tem a fila dela, no worker dos agentes. Se o worker reiniciar, continua de onde parou.
class TinyNotesSyncJob < ApplicationJob
  include SingleRun
  runs_one_at_a_time

  queue_as :fiscal_import
  SUBJECT = 'Notas fiscais do Tiny'.freeze

  # Chamado ao abrir a tela. Só em produção: o banco de desenvolvimento é o mesmo.
  def self.enqueue_if_due
    return unless Rails.env.production?

    Rails.cache.fetch('tiny_notes_sync_check', expires_in: 5.minutes) do
      perform_later if Finance::TinyNotesSync.due?
      true
    end
  rescue StandardError => e
    Rails.logger.error("[TinyNotesSync] não agendou: #{e.class} #{e.message}")
  end

  def perform
    failed = TinyNote.where(xml_state: 'erro').count
    Finance::TinyNotesSync.new.call
    AiFix.supersede!(kind: 'fila', subject: SUBJECT)
    now_failed = TinyNote.where(xml_state: 'erro').count
    alert("#{now_failed} notas do Tiny ficaram sem XML depois de várias tentativas.", 'Veja a coluna Origem = Tiny em Todas as Notas Fiscais.') if now_failed > failed
  rescue StandardError => e
    alert('A busca das notas fiscais no Tiny parou; a tela mostra o que já foi guardado.', "#{e.class}: #{e.message}")
  end

  private

  def alert(summary, reasoning)
    AiFix.log!(kind: 'fila', status: 'falhou', subject: SUBJECT, summary: summary, reasoning: reasoning)
  end
end
