# Aviso de um caso que o Agente de Completude de Pedidos não conseguiu resolver (AiFix "Não corrigiu" ou
# "Falhou"). Fica gravado por usuário (o sino do topo mostra os não lidos) e chega na hora por WebSocket:
# ActionCable + Turbo Streams, no canal [usuário, :ai_alerts] que o topo de toda página assina.
class AiAlert < ApplicationRecord
  STREAM = :ai_alerts
  ALERT_STATUSES = %w[sem_alteracao falhou].freeze
  # O mesmo caso (área + assunto) só avisa de novo depois disso: a rotina tenta de hora em hora.
  REPEAT_AFTER = 24.hours
  LIST_SIZE = 8

  belongs_to :user
  belongs_to :ai_fix

  scope :unread, -> { where(read_at: nil) }
  scope :recent, -> { order(id: :desc) }

  def self.deliver!(fix)
    return [] unless ALERT_STATUSES.include?(fix.status)

    same_case = AiFix.where(kind: fix.kind, subject: fix.subject, source: fix.source).where.not(id: fix.id).select(:id)
    return [] if where(ai_fix_id: same_case).where('created_at > ?', REPEAT_AFTER.ago).exists?

    recipients.map do |user|
      create!(user: user, ai_fix: fix).tap(&:broadcast!)
    end
  rescue StandardError => e
    Rails.logger.error("[AiAlert] aviso da correção #{fix&.id} não enviado: #{e.class} #{e.message}")
    []
  end

  # Quem a configuração do agente escolheu; sem escolha, os administradores.
  def self.recipients
    ids = Array(AiAgentSetting.current.alert_user_ids).map(&:to_i).reject(&:zero?)
    scope = User.active
    ids.any? ? scope.where(id: ids).to_a : scope.joins(:profiles).where(profiles: { id: Profile::ADMIN }).distinct.to_a
  end

  def self.unread_count_for(user) = unread.where(user_id: user.id).count

  def read? = read_at.present?

  # Pela conexão do usuário: toast na hora, item novo no topo da lista do sino e o contador.
  def broadcast!
    target = [user, STREAM]
    Turbo::StreamsChannel.broadcast_append_to(target, target: 'toasts', partial: 'ai_alerts/toast', locals: { alert: self })
    Turbo::StreamsChannel.broadcast_prepend_to(target, target: 'aiAlertList', partial: 'ai_alerts/item', locals: { alert: self })
    Turbo::StreamsChannel.broadcast_replace_to(target, target: 'aiAlertCount', partial: 'ai_alerts/count',
                                                       locals: { count: self.class.unread_count_for(user) })
  end
end
