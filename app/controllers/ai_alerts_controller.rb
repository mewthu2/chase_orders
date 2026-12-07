# Avisos do agente no sino do topo: abrir o sino marca os avisos da pessoa como lidos.
class AiAlertsController < ApplicationController
  def read
    AiAlert.unread.where(user_id: current_user.id).update_all(read_at: Time.current, updated_at: Time.current)
    head :no_content
  end
end
