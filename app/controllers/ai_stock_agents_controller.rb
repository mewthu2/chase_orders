# Agente Especialista do Honey (estoque) em ação: o retrato de estoque que ele lê antes de responder (reservas,
# sincronização com o site, importação de vendas, movimentações) e as últimas perguntas da equipe, com os arquivos
# que ele montou. Só admins (como o agente).
class AiStockAgentsController < ApplicationController
  before_action :require_stock_agent!

  def show
    @agent = Ai::Agents::ESTOQUE
    @snapshot = Ai::StockChat.new(current_user, @agent).snapshot
    @configured = Ai::OpenAi.configured?
    @rules = AiRule.stock.active.count
    messages = AiChatMessage.where(agent: @agent.key)
    @today = messages.where(role: 'user').where('created_at > ?', Time.zone.now.beginning_of_day).count
    @last_answer = messages.where(role: 'assistant').maximum(:created_at)
    @files = ActiveStorage::Attachment.where(record_type: 'AiChatMessage', name: 'files', record_id: messages.select(:id)).count
    @questions = messages.where(role: 'user').includes(:user).order(id: :desc).limit(15).to_a
    answers = messages.where(role: 'assistant').where(id: (@questions.map(&:id).min || 0)..).with_attached_files.order(:id).to_a
    @answers = @questions.to_h { |q| [q.id, answers.find { |a| a.user_id == q.user_id && a.id > q.id }] }
  end

  private

  def require_stock_agent!
    redirect_to root_path, alert: 'Acesso negado.' unless Ai::Agents::ESTOQUE.can?(current_user)
  end
end
