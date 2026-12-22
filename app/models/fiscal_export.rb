# Download em lote das notas fiscais: um ZIP por mês, montado em segundo plano (FiscalExportJob).
class FiscalExport < ApplicationRecord
  STATUSES = {
    'na_fila' => ['Na fila', 'gray'], 'gerando' => ['Gerando', 'blue'],
    'pronto' => ['Pronto', 'green'], 'erro' => ['Falhou', 'red']
  }.freeze
  KEEP_FOR = 7.days
  FILTER_KEYS = %w[mes q tipo status ost rec amb empresa origem].freeze

  belongs_to :user
  has_many_attached :files

  validates :status, inclusion: { in: STATUSES.keys }

  scope :recent, -> { order(id: :desc) }
  scope :running, -> { where(status: %w[na_fila gerando]) }
  scope :expired, -> { where(created_at: ...KEEP_FOR.ago) }

  def running? = status.in?(%w[na_fila gerando])
  def percent = total.positive? ? (done * 100 / total).clamp(0, 100) : 0
end
