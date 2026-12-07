module AiAlertsHelper
  # O sino do agente aparece para quem recebe os avisos (ou já recebeu algum).
  def ai_alert_bell?
    return false unless current_user

    @ai_alert_bell = AiAlert.recipients.include?(current_user) || AiAlert.exists?(user_id: current_user.id) if @ai_alert_bell.nil?
    @ai_alert_bell
  rescue ActiveRecord::StatementInvalid
    false # migração ainda não aplicada
  end
end
