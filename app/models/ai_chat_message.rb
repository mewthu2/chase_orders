# Uma mensagem do chat com o Agente de Completude de Pedidos (ADM › Agentes). role: user (pergunta) ou
# assistant (resposta do agente). Cada usuário tem a sua conversa.
class AiChatMessage < ApplicationRecord
  ROLES = %w[user assistant].freeze

  belongs_to :user

  validates :role, inclusion: { in: ROLES }
  validates :content, presence: true

  scope :chronological, -> { order(:id) }

  def self.for_user(user, limit = 40) = where(user:).order(id: :desc).limit(limit).to_a.reverse

  def assistant? = role == 'assistant'
end
