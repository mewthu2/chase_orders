# ADM › Agentes: os agentes de IA do Honey, com o que cada um está fazendo agora. Só admin.
class AgentsController < ApplicationController
  before_action :admin_only!

  def index
    @agents = Ai::Agents::ALL
    @setting = AiAgentSetting.current
    @radar = Ai::Radar.new
    @configured = Ai::OpenAi.configured?
    @today = AiFix.where('created_at > ?', Time.zone.now.beginning_of_day).group(:status).count
    @rules = AiRule.group(:active).count
    @learned = AiRule.where(source: 'aprendido').count
    @last_action = AiFix.maximum(:created_at)
    @chat = AiChatMessage.for_user(current_user)
  end
end
