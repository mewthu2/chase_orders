module Whatsapp
  # Uma rodada limitada por número, inclusive para atendimentos anteriores ao deploy.
  class AutoClose
    WAIT = 24.hours
    BATCH_SIZE = 50

    def self.call
      # Ler no início da execução, inclusive nas tarefas já enfileiradas.
      return 0 unless Setting.auto_close_enabled?

      Connection.listed.find_each.sum do |connection|
        new(connection).call
      rescue StandardError => error
        Rails.logger.error "[Whatsapp::AutoClose] connection=#{connection.id} error=#{error.class.name}"
        0
      end
    end

    def initialize(connection, now: Time.current)
      @connection = connection
      @cutoff = now - WAIT
    end

    def call
      candidates.count do |id|
        close_if_due(id)
      rescue ActiveRecord::RecordNotFound
        false # contato mesclado ou número removido
      rescue ActiveRecord::RecordInvalid => error
        Rails.logger.warn "[Whatsapp::AutoClose] conversation=#{id} error=#{error.class.name}"
        false
      end
    end

    def candidates
      eligible.order(:last_message_at, :id).limit(BATCH_SIZE).pluck(:id)
    end

    def close_if_due(id)
      # Mesma ordem dos webhooks e dos envios. Não segurar o número entre conversas.
      @connection.with_lock do
        next false if @connection.removed?

        Conversation.uncached do
          conversation = @connection.conversations.lock.find_by(id: id, state: 'open')
          next false unless conversation && eligible.where(id: id).exists?

          # A pausa pode ter sido salva depois da seleção do lote.
          next false unless Setting.auto_close_enabled?(lock: true)

          conversation.update!(state: 'closed', auto_closed_at: Time.current)
          true
        end
      end
    end

    private

    def eligible
      # Olhar a última mensagem de qualquer direção ANTES de filtrar.
      # O índice idx_wa_history atende a mesma ordenação da tela de atendimento.
      # Uma atividade "reopen" reinicia o prazo sem inventar uma mensagem.
      @connection.conversations.where(state: 'open').joins(:contact)
        .where('whatsapp_contacts.provider_jid NOT LIKE ?', '%@g.us')
        .where('whatsapp_conversations.last_message_at < ?', @cutoff)
        .where(<<~SQL.squish, cutoff: @cutoff)
          NOT EXISTS (
            SELECT 1 FROM whatsapp_activities a
            WHERE a.conversation_id = whatsapp_conversations.id
              AND a.action = 'reopen' AND a.created_at >= :cutoff
          )
          AND (
            SELECT m.direction = 'outgoing' AND m.state IN ('sent', 'delivered', 'read')
              AND m.deleted_at IS NULL AND m.sent_at < :cutoff
            FROM whatsapp_messages m
            WHERE m.conversation_id = whatsapp_conversations.id
            ORDER BY m.sent_at DESC, m.id DESC LIMIT 1
          ) = 1
        SQL
    end
  end
end
