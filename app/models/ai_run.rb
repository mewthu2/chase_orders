# Uma tarefa de um agente: a execução de um grafo (Ai::Graph) do começo ao fim. O estado fica salvo depois de cada
# passo, então a tarefa retoma de onde parou se o worker reiniciar, e pode pausar esperando alguém aprovar uma
# ação que altera dados. subject: o que disparou (a pergunta do chat, a conversa do WhatsApp...).
class AiRun < ApplicationRecord
  STATUSES = {
    'rodando' => ['Rodando', 'blue', 'fa-spinner'], 'aguardando_aprovacao' => ['Esperando aprovação', 'yellow', 'fa-hand'],
    'concluida' => ['Concluída', 'green', 'fa-check'], 'falhou' => ['Falhou', 'red', 'fa-triangle-exclamation'],
    'cancelada' => ['Cancelada', 'gray', 'fa-ban']
  }.freeze
  OPEN = %w[rodando aguardando_aprovacao].freeze
  KEEP = 30.days # tarefas do WhatsApp (uma por mensagem) somem depois disso
  STALE = 10.minutes # rodando sem avançar há mais que isso: o worker caiu no meio, retoma

  belongs_to :user, optional: true
  belongs_to :subject, polymorphic: true, optional: true
  has_many :steps, -> { order(:id) }, class_name: 'AiRunStep', dependent: :delete_all

  validates :status, inclusion: { in: STATUSES.keys }

  scope :open, -> { where(status: OPEN) }
  scope :recent, -> { order(id: :desc) }

  def open? = OPEN.include?(status)
  def waiting? = status == 'aguardando_aprovacao'
  def agent_def = Ai::Agents.find(agent)
  def data = (state || {}).with_indifferent_access
  def pending = data[:pending]
  def plan = Array(data[:plan])
  def plan_done = data[:step].to_i

  def graph_class = graph.constantize

  # Aprovar/recusar a ação que a tarefa pediu: grava a decisão e a tarefa segue no worker dos agentes.
  def decide!(approved, user)
    return false unless waiting? && pending

    with_lock do
      self.state = data.merge(decision: { 'approved' => approved, 'by' => user.name, 'at' => Time.current.iso8601 }).to_h
      update!(status: 'rodando')
    end
    AiRunJob.perform_later(id)
    true
  end

  def cancel!(user)
    return false unless open?

    update!(status: 'cancelada', finished_at: Time.current, error: "Cancelada por #{user.name}.")
    graph_class.new(self).on_cancel if graph_class.method_defined?(:on_cancel)
    true
  end

  # Rotina (FixAddressDataJob): retoma as tarefas paradas no meio e apaga as antigas do WhatsApp.
  def self.sweep!
    stale = where(status: 'rodando').where('updated_at < ?', STALE.ago)
    stale.where(agent: 'whatsapp').update_all(status: 'falhou', error: 'Interrompida (o job da conversa parou no meio).', finished_at: Time.current)
    stale.where.not(agent: 'whatsapp').where('created_at > ?', 1.day.ago).find_each { |run| AiRunJob.perform_later(run.id) }
    old = where(agent: 'whatsapp').where('created_at < ?', KEEP.ago).limit(5_000).pluck(:id)
    AiRunStep.where(ai_run_id: old).delete_all
    where(id: old).delete_all
  rescue ActiveRecord::StatementInvalid => e
    Rails.logger.warn("[AiRun] sweep: #{e.message}")
  end
end
