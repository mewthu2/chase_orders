# ADM › Agentes: os agentes de IA do Honey, com o que cada um está fazendo agora. Cada um aparece para quem tem a
# permissão dele (Perfis e Permissões › Agentes); admin vê todos.
class AgentsController < ApplicationController
  before_action :require_some_agent!

  def index
    @agents = Ai::Agents.visible_to(current_user)
    @setting = AiAgentSetting.current
    @radar = Ai::Radar.new
    @configured = Ai::OpenAi.configured?
    @today = AiFix.where('created_at > ?', Time.zone.now.beginning_of_day).group(:status).count
    @rules = AiRule.completude.group(:active).count
    @stock_rules = AiRule.stock.active.count
    @learned = AiRule.completude.where(source: 'aprendido').count
    @last_action = AiFix.maximum(:created_at)
    @chats = @agents.to_h { |agent| [agent.key, AiChatMessage.for_user(current_user, agent: agent.key)] }
  end

  private

  def require_some_agent!
    redirect_to root_path, alert: 'Você não tem acesso a nenhum agente.' if Ai::Agents.visible_to(current_user).empty?
  end
end
