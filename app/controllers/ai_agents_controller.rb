# Agente de Completude de Pedidos (Ver: consulta; Editar: muda): configuração (liga/desliga, confiança mínima, modelo, instruções
# gerais) e as regras que a IA segue. As regras aprendidas aparecem aqui também e podem ser editadas ou desligadas.
class AiAgentsController < ApplicationController
  guard_screen :agent_completude

  MODELS = [['gpt-4.1 (recomendado)', 'gpt-4.1'], ['gpt-4.1-mini (mais barato)', 'gpt-4.1-mini'], ['gpt-4o', 'gpt-4o'], ['o4-mini (raciocina mais)', 'o4-mini']].freeze

  def show
    @setting = AiAgentSetting.current
    @rules = AiRule.completude.ordered.includes(:user).to_a
    @configured = Ai::OpenAi.configured?
    @stats = AiFix.where('created_at > ?', 30.days.ago).group(:status).count
    @feedback = AiFix.where.not(feedback: nil).group(:feedback).count
    @users = User.active.includes(:profiles).order(:name).to_a
    @wa_connections = Whatsapp::Connection.order(:name).to_a
    @wa_default = Ai::CustomerContact.support_connection
  end

  def update
    setting = AiAgentSetting.current
    attrs = params.require(:ai_agent_setting).permit(:enabled, :ncm_enabled, :address_enabled, :note_enabled, :queue_enabled, :min_confidence, :model, :instructions, :whatsapp_enabled, :whatsapp_connection_id, :whatsapp_message)
    attrs[:min_confidence] = attrs[:min_confidence].to_s.tr(',', '.').to_f / 100 if attrs.key?(:min_confidence)
    attrs[:alert_user_ids] = Array(params.dig(:ai_agent_setting, :alert_user_ids)).map(&:to_i).reject(&:zero?).uniq if params.dig(:ai_agent_setting, :alert_user_ids)
    if setting.update(attrs)
      redirect_to ai_agent_path, notice: 'Configuração do agente salva. Vale a partir do próximo caso.'
    else
      redirect_to ai_agent_path, alert: setting.errors.full_messages.to_sentence
    end
  end
end
