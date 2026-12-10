# Uma mensagem do chat com um agente (ADM › Agentes, no card do agente). role: user (pergunta) ou assistant
# (resposta do agente); agent: a chave do agente (Ai::Agents). Cada usuário tem uma conversa com cada agente.
class AiChatMessage < ApplicationRecord
  ROLES = %w[user assistant].freeze

  belongs_to :user
  has_many_attached :files # planilhas e PDFs que o agente montou na resposta (Ai::StockChat)

  validates :role, inclusion: { in: ROLES }
  validates :content, presence: true

  scope :chronological, -> { order(:id) }

  def self.for_user(user, agent: 'completude', limit: 40) = where(user:, agent:).with_attached_files.order(id: :desc).limit(limit).to_a.reverse

  def assistant? = role == 'assistant'
end
