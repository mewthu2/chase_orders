# Chat com o Agente de Completude de Pedidos em ADM › Agentes. Só admin; o agente só responde, não altera nada.
class AiChatsController < ApplicationController
  before_action :admin_only!

  def create
    question = params[:question].to_s
    answer = Ai::Chat.new(current_user).ask(question)
    messages = current_user.ai_chat_messages.where('id >= ?', answer.id - 1).chronological.to_a
    respond_to do |format|
      format.json { render json: { html: render_to_string(partial: 'ai_chats/message', collection: messages, as: :message, formats: [:html]) } }
      format.html { redirect_to agents_path(anchor: 'chat') }
    end
  rescue ArgumentError => e
    respond_to do |format|
      format.json { render json: { error: e.message }, status: :unprocessable_entity }
      format.html { redirect_to agents_path(anchor: 'chat'), alert: e.message }
    end
  end

  # "Nova conversa": apaga a conversa do usuário.
  def destroy
    current_user.ai_chat_messages.delete_all
    redirect_to agents_path(anchor: 'chat')
  end
end
