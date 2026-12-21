# Nota fiscal de entrada (compra de fornecedor) lida do XML da NF-e, com os itens. Base da Colocação de estoque:
# a soma do que vai ao Log02 e ao Log03 tem que bater SKU a SKU com estes itens (pode ir tudo para um lado só).
class StockEntry < ApplicationRecord
  STATUSES = {
    'aguardando' => ['Aguardando colocação', 'yellow', 'Ainda não subiu arquivo do Log02 nem do Log03.'],
    'em_colocacao' => ['Em colocação', 'blue', 'Já tem arquivo ou nota de remessa, mas a conferência não bateu ou falta nota autorizada.'],
    'colocada' => ['Colocada', 'green', 'A conferência bateu e as notas de remessa dos lados com arquivo estão autorizadas.']
  }.freeze

  belongs_to :company, optional: true
  belongs_to :created_by, class_name: 'User', optional: true
  belongs_to :scheduling_emailed_by, class_name: 'User', optional: true
  has_one :confirmation, class_name: 'StockEntryConfirmation', dependent: :restrict_with_exception
  has_many :items, -> { order(:position) }, class_name: 'StockEntryItem', dependent: :delete_all
  has_one :simulation, class_name: 'StockEntrySimulation'
  has_many :placements, class_name: 'StockPlacement', dependent: :destroy
  has_one_attached :xml

  validates :access_key, presence: true, uniqueness: true, format: { with: /\A\d{44}\z/ }
  validates :number, presence: true

  scope :recent, -> { order(issued_at: :desc, id: :desc) }

  def placement(side) = placements.detect { |p| p.side == side }

  # Quantidade da nota por SKU (o mesmo SKU pode vir em mais de uma linha).
  def quantities
    items.each_with_object(Hash.new(0)) { |i, acc| acc[i.sku] += i.quantity.to_i }
  end

  # Valor unitário por SKU para a remessa: o da nota (média ponderada se o SKU vier repetido).
  def unit_prices
    items.group_by(&:sku).transform_values do |list|
      qty = list.sum { |i| i.quantity.to_d }
      qty.positive? ? (list.sum { |i| i.quantity.to_d * i.unit_price.to_d } / qty).round(6) : list.first.unit_price.to_d
    end
  end

  def pieces = items.sum { |i| i.quantity.to_i }

  def status
    sides = StockPlacement::SIDES.keys
    used = sides.filter_map { |s| placement(s) }
    return 'colocada' if used.any? && used.all?(&:authorized_note) && (balanced? || both_sides?)
    return 'em_colocacao' if placements.any?

    'aguardando'
  end

  # Conferência SKU a SKU: [{ sku:, description:, entry:, log02:, log03:, diff: }], com os SKUs que estão só no CSV.
  def reconciliation
    entry = quantities
    by_side = StockPlacement::SIDES.keys.index_with { |s| placement(s)&.quantities || {} }
    descriptions = items.to_h { |i| [i.sku, i.description] }
    skus = (entry.keys + by_side.values.flat_map(&:keys)).uniq
    skus.map do |sku|
      log02 = by_side['log02'][sku].to_i
      log03 = by_side['log03'][sku].to_i
      { sku: sku, description: descriptions[sku], entry: entry[sku].to_i, log02: log02, log03: log03,
        diff: log02 + log03 - entry[sku].to_i, outside: !entry.key?(sku) }
    end
  end

  def both_sides? = StockPlacement::SIDES.keys.all? { |s| placement(s) }
  def any_side? = StockPlacement::SIDES.keys.any? { |s| placement(s) }

  # Bate quando há arquivo em pelo menos um lado e Log02 + Log03 = nota em todo SKU (lado sem arquivo conta 0).
  def balanced? = any_side? && reconciliation.all? { |r| r[:diff].zero? && !r[:outside] }

  # Preserva o histórico de compras confirmadas e o das entradas que já têm uma remessa ativa.
  def locked? = confirmation.present? || placements.any?(&:active_note)

  # O e-mail de agendamento no Correios pode sair: a conferência bateu e todo lado com arquivo tem a remessa autorizada.
  def schedulable? = status == 'colocada'
end
