# Chat com um agente, no card dele em ADM › Agentes. Quem vê o agente (a permissão dele em Perfis e Permissões)
# conversa; o agente só responde, não altera nada.
class AiChatsController < ApplicationController
  before_action :set_agent

  def create
    answer = Ai::Chat.new(current_user, @agent).ask(params[:question].to_s)
    messages = current_user.ai_chat_messages.where(agent: @agent.key).where('id >= ?', answer.id - 1).chronological.to_a
    respond_to do |format|
      format.json { render json: { html: render_to_string(partial: 'ai_chats/message', collection: messages, as: :message, formats: [:html]) } }
      format.html { redirect_to agents_path(anchor: "chat-#{@agent.key}") }
    end
  rescue ArgumentError => e
    respond_to do |format|
      format.json { render json: { error: e.message }, status: :unprocessable_entity }
      format.html { redirect_to agents_path(anchor: "chat-#{@agent.key}"), alert: e.message }
    end
  end

  # "Nova conversa": apaga a conversa do usuário com esse agente.
  def destroy
    current_user.ai_chat_messages.where(agent: @agent.key).delete_all
    redirect_to agents_path(anchor: "chat-#{@agent.key}")
  end

  private

  def set_agent
    @agent = Ai::Agents.find(params[:agent].presence || Ai::Agents::COMPLETUDE.key)
    return if @agent&.can?(current_user)

    respond_to do |format|
      format.json { render json: { error: 'Você não tem acesso a este agente.' }, status: :forbidden }
      format.html { redirect_to root_path, alert: 'Você não tem acesso a este agente.' }
    end
  end
end
