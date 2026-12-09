# Sugestão de melhoria do Honey (botão "Melhorias" do cabeçalho). Quem sugere vê só as suas e a
# resposta; admins veem todas, mudam a situação e respondem. Prints vão para o bucket como nos chamados.
class HoneySuggestion < ApplicationRecord
  include HasTicketAttachments

  STATUSES = {
    'nova' => { label: 'Nova', tone: 'blue', icon: 'fa-wand-magic-sparkles' },
    'em_analise' => { label: 'Em análise', tone: 'yellow', icon: 'fa-magnifying-glass' },
    'feita' => { label: 'Feita', tone: 'green', icon: 'fa-check' },
    'recusada' => { label: 'Não vai ser feita', tone: 'gray', icon: 'fa-ban' }
  }.freeze

  belongs_to :user
  belongs_to :responded_by, class_name: 'User', optional: true

  validates :status, inclusion: { in: STATUSES.keys }
  validates :link, length: { maximum: 1000 }
  validate :something_to_suggest

  scope :recent, -> { order(created_at: :desc) }
  scope :pending, -> { where(status: 'nova') }

  def self.visible_to(user)
    user.admin? ? all : where(user_id: user.id)
  end

  def status_label = STATUSES.dig(status, :label)
  def status_tone = STATUSES.dig(status, :tone)
  def status_icon = STATUSES.dig(status, :icon)

  # Link clicável só se for http(s): evita javascript: e afins.
  def safe_link
    link.to_s.strip if link.to_s.strip.match?(%r{\Ahttps?://}i)
  end

  def respond!(by:, response:, status:)
    update(response: response.presence, status: status.presence || self.status,
           responded_by: by, responded_at: Time.current)
  end

  private

  def something_to_suggest
    return if link.present? || notes.present? || attachments.attached?

    errors.add(:base, 'Conte a melhoria: preencha as observações, um link ou anexe um print')
  end
end
