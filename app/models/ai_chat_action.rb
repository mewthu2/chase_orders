# O que a IA fez a pedido de alguém com superpoderes no chat (Ai::ChatActions): quem pediu, a ação, os dados e o
# resultado. É o histórico para conferir depois.
class AiChatAction < ApplicationRecord
  belongs_to :user

  validates :tool, presence: true

  scope :recent, -> { order(id: :desc) }
end
