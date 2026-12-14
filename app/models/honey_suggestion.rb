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
  # Prints da resposta do admin (o que foi feito, como usar), separados dos que a pessoa mandou na sugestão.
  has_many_attached :response_attachments
  validate :response_attachments_are_acceptable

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

  # Prints novos somam aos que a resposta já tinha (editar a resposta não apaga os anteriores).
  def respond!(by:, response:, status:, files: [])
    files = Array(files).compact_blank
    response_attachments.attach(files) if files.any?
    update(response: response.presence, status: status.presence || self.status,
           responded_by: by, responded_at: Time.current)
  end

  private

  def response_attachments_are_acceptable
    return unless response_attachments.attached?

    if response_attachments.size > HasTicketAttachments::MAX_FILES * 2
      errors.add(:response_attachments, "no máximo #{HasTicketAttachments::MAX_FILES * 2} prints na resposta")
    end
    response_attachments.each do |file|
      unless HasTicketAttachments::ALLOWED_CONTENT_TYPES.include?(file.blob.content_type)
        errors.add(:response_attachments, "#{file.filename}: tipo não permitido (use PNG, JPG, GIF, WEBP ou PDF)")
      end
      errors.add(:response_attachments, "#{file.filename}: maior que 10 MB") if file.blob.byte_size > HasTicketAttachments::MAX_FILE_SIZE
    end
  end

  def something_to_suggest
    return if link.present? || notes.present? || attachments.attached?

    errors.add(:base, 'Conte a melhoria: preencha as observações, um link ou anexe um print')
  end
end
