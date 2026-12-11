# Agentes › Tarefas: cada execução de um agente (pergunta do chat, tarefa em passos, mensagem do WhatsApp), com o
# plano, cada passo, quanto levou e o resultado. Quem vê o agente vê as tarefas dele; aprovar ou recusar uma ação
# pendente: quem pediu ou um admin.
class AiRunsController < ApplicationController
  before_action :set_run, only: %i[show approve reject cancel]

  PER_PAGE = 25

  def index
    @agents = Ai::Agents.visible_to(current_user)
    return redirect_to(root_path, alert: 'Você não tem acesso a nenhum agente.') if @agents.empty?

    @agent = @agents.find { |a| a.key == params[:agent] } || @agents.first
    scope = AiRun.where(agent: @agent.key)
    scope = scope.where(status: params[:st]) if AiRun::STATUSES.key?(params[:st])
    scope = scope.where(user: current_user) if params[:mine] == '1'
    @counts = AiRun.where(agent: @agent.key).group(:status).count
    @runs = scope.includes(:user).recent.paginate(page: params[:page], per_page: PER_PAGE)
  end

  def show
    @steps = @run.steps.to_a
    @conversation = whatsapp_conversation
    respond_to do |format|
      format.html
      format.json { render json: { status: @run.status, open: @run.open?, html: render_to_string(partial: 'ai_runs/progress', locals: { run: @run }, formats: [:html]) } }
    end
  end

  def approve = decide(true)
  def reject = decide(false)

  def cancel
    if can_decide? && @run.cancel!(current_user)
      redirect_back fallback_location: ai_run_path(@run), notice: 'Tarefa cancelada.'
    else
      redirect_back fallback_location: ai_run_path(@run), alert: 'Esta tarefa não pode ser cancelada.'
    end
  end

  private

  def set_run
    @run = AiRun.find(params[:id])
    @agent = @run.agent_def
    redirect_to root_path, alert: 'Você não tem acesso a este agente.' unless @agent&.can?(current_user)
  end

  def can_decide? = current_user.admin? || @run.user_id == current_user.id
  helper_method :can_decide?

  # Tarefa do agente do WhatsApp: a conversa com o cliente aparece na tarefa (quem atende o número pode
  # enviar a sugestão do agente, editar ou escrever uma mensagem).
  def whatsapp_conversation
    return unless @run.subject_type == 'Whatsapp::Conversation'
    return unless current_user.can_access_screen?('whatsapp_attend')

    Whatsapp::Conversation.visible_to(current_user).includes(:contact, :connection).find_by(id: @run.subject_id)
  end

  def decide(approved)
    unless can_decide? && @run.decide!(approved, current_user)
      return respond_to do |format|
        format.json { render json: { error: 'Esta ação não está mais esperando aprovação.' }, status: :unprocessable_entity }
        format.html { redirect_back fallback_location: ai_run_path(@run), alert: 'Esta ação não está mais esperando aprovação.' }
      end
    end

    respond_to do |format|
      format.json { render json: { ok: true } }
      format.html { redirect_back fallback_location: ai_run_path(@run), notice: approved ? 'Aprovado: a tarefa segue.' : 'Recusado: a tarefa segue sem essa ação.' }
    end
  end
end
