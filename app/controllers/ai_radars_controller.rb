# Agente em ação: onde o Agente de Completude de Pedidos está atuando agora (NCM, CEP, nota rejeitada) e o
# que ele fez por último. A página se atualiza sozinha.
class AiRadarsController < ApplicationController
  guard_screen :agent_completude

  FEED_PER_PAGE = 8

  def show
    @radar = Ai::Radar.new
    @feed = AiFix.recent.paginate(page: params[:page], per_page: FEED_PER_PAGE)
    @setting = AiAgentSetting.current
    @configured = Ai::OpenAi.configured?
    @last_action = AiFix.maximum(:created_at)
    @today = AiFix.where('created_at > ?', Time.zone.now.beginning_of_day).group(:status).count
  end
end
