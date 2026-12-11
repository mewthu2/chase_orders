# Chat com um agente, no card dele em Geral › Agentes. Quem vê o agente (a permissão dele em Perfis e Permissões)
# conversa (o de estoque, só admins). A resposta pode trazer arquivos (planilha/PDF) anexados à mensagem. A resposta sai num job (AiChatJob) e a tela pergunta
# por ela (show) até chegar.
class AiChatsController < ApplicationController
  before_action :set_agent

  # A resposta da pergunta `after` já chegou?
  def show
    answers = scope.where('id > ?', params[:after].to_i).where(role: 'assistant').with_attached_files.chronological.to_a
    run = AiRun.find_by(subject_type: 'AiChatMessage', subject_id: params[:after].to_i) if answers.empty?
    render json: { done: answers.any?, html: render_to_string(partial: 'ai_chats/message', collection: answers, as: :message, formats: [:html]),
                   open: run&.open?, waiting: run&.waiting?,
                   progress: run && render_to_string(partial: 'ai_runs/progress', locals: { run: }, formats: [:html]) }
  end

  def create
    question = @agent.chat_class.new(current_user, @agent).ask(params[:question].to_s)
    respond_to do |format|
      format.json do
        render json: { after: question.id, poll: ai_chat_path(agent: @agent.key, after: question.id, format: :json),
                       html: render_to_string(partial: 'ai_chats/message', locals: { message: question }, formats: [:html]) }
      end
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
    scope.joins(:files_attachments).distinct.each { |m| m.files.purge_later } # planilhas/PDFs da conversa
    scope.delete_all
    redirect_to agents_path(anchor: "chat-#{@agent.key}")
  end

  private

  def scope = current_user.ai_chat_messages.where(agent: @agent.key)

  def set_agent
    @agent = Ai::Agents.find(params[:agent].presence || Ai::Agents::COMPLETUDE.key)
    return if @agent&.chat? && @agent.can?(current_user)

    respond_to do |format|
      format.json { render json: { error: 'Você não tem acesso a este agente.' }, status: :forbidden }
      format.html { redirect_to root_path, alert: 'Você não tem acesso a este agente.' }
    end
  end
end
