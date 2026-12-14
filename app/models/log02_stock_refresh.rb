# Uma atualização do retrato do estoque do Log02 (Log02StockSnapshotJob): andamento e resultado.
class Log02StockRefresh < ApplicationRecord
  belongs_to :user, optional: true

  # Rodada parada há tanto tempo (worker reiniciou no meio) não segura o botão para sempre.
  STALE_AFTER = 30.minutes

  scope :recent, -> { order(created_at: :desc) }

  def self.running
    where(status: 'running').where('updated_at > ?', STALE_AFTER.ago).recent.first
  end

  def self.last_finished
    where(status: %w[done error]).recent.first
  end

  def running? = status == 'running'

  def progress
    total.positive? ? (done * 100.0 / total).round : 0
  end
end
