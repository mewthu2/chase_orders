# Agente em ação: onde o Agente de Completude de Pedidos está atuando agora (NCM, CEP, nota rejeitada) e o
# que ele fez por último. A página se atualiza sozinha.
class AiRadarsController < ApplicationController
  guard_screen :fiscal_notes

  def show
    @radar = Ai::Radar.new
    @feed = AiFix.recent.limit(20).to_a
    @setting = AiAgentSetting.current
    @configured = Ai::OpenAi.configured?
    @last_action = @feed.first&.created_at
    @today = AiFix.where('created_at > ?', Time.zone.now.beginning_of_day).group(:status).count
  end
end
