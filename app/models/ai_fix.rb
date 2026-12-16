# O que a IA de correção fez num pedido, produto ou nota parado. Ver Ai::Doctor.
class AiFix < ApplicationRecord
  KINDS = {
    'ncm' => ['NCM do produto', 'purple', 'fas fa-barcode'],
    'endereco' => ['Endereço de entrega', 'blue', 'fas fa-map-location-dot'],
    'nota_fiscal' => ['Nota fiscal rejeitada', 'orange', 'fas fa-file-invoice'],
    'fila' => ['Filas: Correios, nota e XML', 'teal', 'fas fa-layer-group']
  }.freeze
  STATUSES = {
    'aplicada' => ['Corrigido', 'green', 'A IA gravou a correção; a próxima rodada da rotina usa o dado novo.'],
    'sem_alteracao' => ['Não corrigiu', 'yellow', 'A IA analisou e não achou uma correção segura: precisa de alguém.'],
    'falhou' => ['Falhou', 'red', 'A análise não terminou (OpenAI fora do ar, chave inválida ou erro interno).'],
    'superado' => ['Resolvido depois', 'gray', 'Caso que o agente não tinha resolvido, mas que andou depois: um registro mais novo do mesmo caso ou o pedido seguiu.']
  }.freeze
  # Casos ainda abertos: o que precisa de alguém.
  OPEN_STATUSES = %w[sem_alteracao falhou].freeze
  SOURCES = { 'modelo_irmao' => 'Outro tamanho do mesmo modelo', 'ia' => 'IA (OpenAI)', 'sefaz' => 'Consulta à SEFAZ', 'equipe' => 'Equipe (sugestão)', 'cliente' => 'Cliente (WhatsApp)', 'acompanhamento' => 'Acompanhamento do pedido', 'robo_tiny' => 'Robô do Tiny (tela)' }.freeze

  FEEDBACKS = { 'certo' => ['Certo', 'green'], 'errado' => ['Errado', 'red'], 'sugerido' => ['Correção sugerida', 'blue'] }.freeze

  belongs_to :record, polymorphic: true, optional: true
  belongs_to :feedback_user, class_name: 'User', optional: true
  has_many :ai_rules, dependent: :nullify
  has_many :ai_alerts, dependent: :delete_all

  # O que o agente não conseguiu resolver vira aviso na hora para quem acompanha (AiAlert, por WebSocket).
  after_create_commit -> { AiAlert.deliver!(self) }, if: -> { AiAlert::ALERT_STATUSES.include?(status) }
  # Registro novo do mesmo caso (corrigido, analisado de novo ou sugerido pela equipe): os "Não corrigiu" e
  # "Falhou" anteriores dele saem da lista do que precisa de alguém.
  after_create_commit -> { self.class.supersede!(kind:, subject:, before_id: id) }

  validates :kind, inclusion: { in: KINDS.keys }
  validates :status, inclusion: { in: STATUSES.keys }
  validates :subject, presence: true

  scope :recent, -> { order(id: :desc) }

  def self.log!(**attrs)
    attrs[:summary] = attrs[:summary].to_s.first(4_000) if attrs[:summary]
    attrs[:reasoning] = attrs[:reasoning].to_s.first(4_000) if attrs[:reasoning]
    create!(attrs)
  rescue StandardError => e
    Rails.logger.error("[AiFix] não gravou o registro: #{e.class} #{e.message}")
    nil
  end

  def applied? = status == 'aplicada'

  # Marca como "Resolvido depois" os casos abertos do mesmo assunto (anteriores a before_id, se dado) e lê os
  # avisos deles no sino.
  def self.supersede!(kind:, subject:, before_id: nil)
    scope = where(kind:, subject:, status: OPEN_STATUSES)
    scope = scope.where('id < ?', before_id) if before_id
    ids = scope.pluck(:id)
    return 0 if ids.empty?

    AiAlert.where(ai_fix_id: ids, read_at: nil).update_all(read_at: Time.current)
    where(id: ids).update_all(status: 'superado', updated_at: Time.current)
  rescue StandardError => e
    Rails.logger.error("[AiFix] não marcou os casos anteriores de #{subject}: #{e.class} #{e.message}")
    0
  end

  # Pedido com endereço corrigido cujo acompanhamento terminou (Ai::CustomerContact.follow!): nota emitida
  # (nota_em) ou, nos registros antigos, código de rastreio (rastreio_em).
  def tracked? = payload.is_a?(Hash) && (payload['nota_em'].present? || payload['rastreio_em'].present?)
  def tracking_note
    return unless tracked?
    return "Nota emitida em #{I18n.l(Time.zone.parse(payload['nota_em']), format: '%d/%m %H:%M')}." if payload['nota_em'].present?

    "Chegou ao rastreio#{" (#{payload['rastreio']})" if payload['rastreio'].present?} em #{I18n.l(Time.zone.parse(payload['rastreio_em']), format: '%d/%m %H:%M')}."
  end
end
