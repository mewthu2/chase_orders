module Whatsapp
  class Conversation < ApplicationRecord
    belongs_to :connection
    belongs_to :contact
    belongs_to :assignee, class_name: 'User', optional: true
    has_many :messages, dependent: :restrict_with_exception
    has_many :reads, dependent: :delete_all
    has_many :activities, dependent: :restrict_with_exception
    has_many :gaps, class_name: 'Whatsapp::AutomationGap', dependent: :delete_all
    BULK_CLOSE_LIMIT = 100
    STAGES = { 'pending' => 'Pendente', 'responding' => 'Respondendo', 'finished' => 'Finalizado' }.freeze
    validates :state, inclusion: { in: %w[open closed] }
    validates :stage, inclusion: { in: STAGES.keys }
    # "Finalizado" e "encerrada" são a mesma coisa; a situação acompanha o estado.
    before_save do
      if will_save_change_to_state?
        if state == 'closed'
          self.stage = 'finished'
          clear_agent_draft
        else
          self.auto_closed_at = nil
          self.stage = 'responding' if stage == 'finished'
        end
      end
    end
    # Modo conversa ligado agora: guarda quando, para desligar sozinho depois do tempo da automação.
    before_save { self.agent_paused_at = Time.current if will_save_change_to_agent_paused? && agent_paused? }
    # Agenda o fim do prazo para o agente voltar sozinho (e sugerir) quando a equipe parar de escrever.
    after_commit :schedule_agent_resume, if: -> { saved_change_to_agent_paused_at? && agent_paused? && agent_paused_at }
    validate { errors.add(:contact, 'de outro número') if contact && contact.connection_id != connection_id }

    def self.visible_to(user) = where(connection_id: Connection.visible_to(user).select(:id))

    # A prévia pode não mudar se a mensagem chegar atrasada ou repetir o texto e a hora.
    # Leia o maior ID no mesmo SELECT da conversa para a versão corresponder à lista exibida.
    scope :with_message_cursor, -> {
      select('whatsapp_conversations.*',
        '(SELECT MAX(m.id) FROM whatsapp_messages m WHERE m.conversation_id = whatsapp_conversations.id) AS max_message_id')
    }

    def close_version
      return unless state == 'open' && has_attribute?(:max_message_id)
      # Contact#absorb! pode trocar o contato sem alterar updated_at.
      "#{cache_key_with_version}:#{contact_id}:#{self[:max_message_id].to_i}"
    end

    def unread_count(user)
      cursor = reads.find_by(user_id: user.id)&.last_message_id || 0
      messages.where(direction: 'incoming', historical: false).where('id > ?', cursor).count
    end

    def stage_label = STAGES[stage]

    def clear_agent_draft
      self.agent_draft = nil
      self.agent_draft_finish = false
      self.agent_draft_for_id = nil
    end

    # Chamado com conversa e contato bloqueados. A troca só afeta o vínculo
    # local. Nunca edita o cadastro Shopify, mescla clientes ou envia mensagem.
    def change_customer!(customer, user:, agent: false, confirm_identity: false)
      confirmation = customer.shopify_customer_id if confirm_identity && !agent && customer
      return if contact.customer_id == customer&.id && (!confirmation || confirmation == contact.confirmed_shopify_customer_id)

      contact.update!(customer: customer, confirmed_shopify_customer_id: confirmation)
      clear_agent_draft
      self.agent_note = nil
      save!
      action = agent ? 'agent_link_customer' : 'link_customer'
      activities.create!(user: user, action: confirmation ? 'confirm_customer' : action)
    end

    # O cliente escreveu: conversa finalizada volta a ficar pendente, e o agente volta a valer.
    def customer_wrote!
      attrs = {}
      if state == 'closed' || stage == 'finished'
        attrs.merge!(state: 'open', stage: 'pending', agent_paused: false, needs_human: false, agent_note: nil)
      end
      assign_attributes(attrs)
      save! if changed?
    end

    # Alguém da equipe respondeu (pelo Honey ou pelo celular).
    def team_replied!(pause_agent: false)
      # Um eco do celular ou uma notificação automática não é um pedido para reabrir.
      return if auto_closed_at?

      self.state = 'open'
      self.stage = 'responding'
      self.needs_human = false
      self.agent_note = nil if pause_agent || agent_note == AgentJob::THINKING
      if pause_agent
        self.agent_paused = true
        self.agent_paused_at = Time.current # a equipe segue conversando: o prazo recomeça
      end
      clear_agent_draft
      save! if changed?
    end

    # Quando o modo conversa desliga sozinho (nil: não está ligado ou só desliga à mão).
    def agent_paused_until(automation = Automation.active_for(connection_id))
      minutes = automation&.conversation_mode_minutes.to_i
      return unless agent_paused? && minutes.positive?

      (agent_paused_at || updated_at) + minutes.minutes
    end

    # Passou o tempo do modo conversa: o agente volta a valer nesta conversa.
    def expire_agent_pause!(automation = Automation.active_for(connection_id))
      until_at = agent_paused_until(automation)
      return false unless until_at && until_at <= Time.current

      update!(agent_paused: false, agent_paused_at: nil)
      true
    end

    def schedule_agent_resume
      until_at = agent_paused_until
      ResumeAgentJob.set(wait_until: until_at + 1.second).perform_later(id) if until_at
    end

    # Mesma pessoa em duas conversas (LID e número): traz tudo da outra para esta e apaga a outra.
    def absorb!(other)
      return if other.id == id
      transaction do
        Message.where(conversation_id: other.id).update_all(conversation_id: id)
        Activity.where(conversation_id: other.id).update_all(conversation_id: id)
        AutomationGap.where(conversation_id: other.id).update_all(conversation_id: id)
        other.reads.each do |read|
          cursor = reads.find_or_initialize_by(user_id: read.user_id)
          cursor.last_message_id = [cursor.last_message_id.to_i, read.last_message_id.to_i].max
          cursor.save!
        end
        other.reads.delete_all
        # A prévia acompanha a última mensagem. Um histórico ou eco de outro
        # identificador do mesmo cliente não pode reabrir o atendimento.
        newer = other.last_message_at && (!last_message_at || other.last_message_at > last_message_at)
        source = newer ? other : self
        closed = [self, other].select(&:auto_closed_at?).max_by(&:auto_closed_at)
        if closed
          opened = closed == self ? other : self
          source = if opened.state == 'open' &&
              (messages.where(direction: 'incoming', historical: false).where('sent_at >= ?', closed.auto_closed_at.change(usec: 0)).exists? ||
               activities.where(action: 'reopen').where('created_at > ?', closed.auto_closed_at).exists?)
            opened
          else
            closed
          end
        end
        assign_attributes(other.attributes.slice('last_message_at', 'last_message_preview')) if newer
        if source == other
          assign_attributes(other.attributes.slice(*%w[state stage auto_closed_at agent_paused agent_paused_at needs_human
            agent_note agent_draft agent_draft_finish agent_draft_for_id]))
        end
        self.assignee_id ||= other.assignee_id
        save!
        other.reload.destroy!
      end
    end

    def mark_read!(user, message_id)
      with_lock do
        cursor = reads.find_or_initialize_by(user: user)
        cursor.last_message_id = [cursor.last_message_id || 0, messages.where('id <= ?', message_id.to_i).maximum(:id) || 0].max
        cursor.save!
      end
    end
  end
end
