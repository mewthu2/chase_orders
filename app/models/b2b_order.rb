class B2bOrder < ApplicationRecord
  # Preço inicial do item no Abastecimento Lojas, em % do varejo: 80% do varejo com mais 80% de desconto.
  STOCK_TRANSFER_PRICE_PERCENT = 16

  belongs_to :client, optional: true
  belongs_to :transfer_location, optional: true
  belongs_to :carrier, optional: true
  # Dados da NF-e editáveis na aba Nota fiscal antes da autorização (Nfe::Generator usa na emissão).
  belongs_to :nf_carrier, class_name: 'Carrier', optional: true
  NF_FREIGHT_MODES = { '0' => 'Por conta do remetente (CIF)', '1' => 'Por conta do destinatário (FOB)', '2' => 'Por conta de terceiros',
                       '3' => 'Transporte próprio do remetente', '4' => 'Transporte próprio do destinatário', '9' => 'Sem frete' }.freeze
  validates :nf_freight_mode, inclusion: { in: NF_FREIGHT_MODES.keys }, allow_blank: true
  validates :nf_additional_info, length: { maximum: 4000 }
  belongs_to :user
  has_many :b2b_order_items, dependent: :destroy
  accepts_nested_attributes_for :b2b_order_items, allow_destroy: true, reject_if: :all_blank

  has_many :fiscal_notes, dependent: :nullify

  # Pedido de devolução (substituição de peças devolvidas, sem cobrança): vinculado ao original quando ele está no
  # Honey; a NF-e sai pela configuração de devolução e leva a chave da nota original e a da devolução do lojista.
  belongs_to :replacement_of, class_name: 'B2bOrder', optional: true, inverse_of: :replacement_orders
  has_many :replacement_orders, class_name: 'B2bOrder', foreign_key: :replacement_of_id, inverse_of: :replacement_of, dependent: :nullify
  before_validation :normalize_nfe_keys
  validate :nfe_keys_are_valid
  has_many :attempts, dependent: :nullify

  # Financeiro: consultor que vendeu (sem cadastro fica só o nome em salesperson_name) e parcelas a receber.
  belongs_to :consultant, optional: true
  has_many :payments, -> { order(:number) }, class_name: 'B2bOrderPayment', dependent: :destroy
  # Depois dos itens (o autosave deles roda antes): as parcelas acompanham o total, a forma e os prazos.
  after_save :sync_payments, if: :sale?
  # O nome digitado no campo Consultor vincula o cadastro quando bate com um (sem diferenciar maiúsculas e espaços).
  before_validation :match_consultant, if: -> { sale? && salesperson_name_changed? }

  # b2c_transfer: transferência do estoque B2B para a filial B2C (destinatário fixo, ver B2bTinyService).
  enum :kind, { sale: 0, stock_transfer: 1, b2c_transfer: 2 }
  # Sentido da transferência B2C. b2c_to_b2b não entra no Log02 nem no Correios e não reserva estoque: só gera a
  # nota de transferência (emitida pela filial B2C) e a de remessa (emitida pela filial B2B).
  enum :transfer_direction, { b2b_to_b2c: 0, b2c_to_b2b: 1 }, validate: true
  DIRECTION_LABELS = { 'b2b_to_b2c' => 'B2B → B2C', 'b2c_to_b2b' => 'B2C → B2B' }.freeze
  enum :status, {
    aberto: 0, aprovado: 1, preparando_envio: 2, faturado: 3,
    pronto_para_envio: 4, enviado: 5, nao_entregue: 6,
    dados_incompletos: 7, cancelado: 8
  }
  enum :price_list, { standard: 0, transfer: 1 }
  enum :freight_paid_by, { shipper: 0, recipient: 1 }

  # Serviços de frete do Correios Log (forma_frete no Tiny). O fluxo dos Correios do Honey
  # (HoneyB2bLog) só aceita exatamente estes nomes.
  SEDEX_12 = 'SEDEX 12 CORREIOS LOG+'.freeze
  FREIGHT_SERVICES = ['SEDEX CORREIOS LOG+', 'PAC CORREIOS LOG+', 'SEDEX HOJE LOG+', SEDEX_12].freeze
  # Pedido do atacado: Correios Log por SEDEX ou SEDEX 12 (ou transportadora, que não usa serviço).
  SALE_FREIGHT_SERVICES = ['SEDEX CORREIOS LOG+', SEDEX_12].freeze
  # Abastecimento por SEDEX normal (sem mão própria).
  STOCK_TRANSFER_SEDEX = 'SEDEX CORREIOS LOG+'.freeze

  # Forma de pagamento combinada com o cliente do atacado. É só registro: vai nas observações do pedido no
  # Tiny, sem gerar cobrança.
  PAYMENT_METHODS = { 'boleto' => 'Boleto', 'pix' => 'PIX', 'cartao' => 'Cartão' }.freeze
  DISCOUNT_TYPES = { 'amount' => 'R$', 'percent' => '%' }.freeze
  # Boleto e cartão podem ser parcelados: a condição de pagamento lista os dias de cada vencimento, como no Tiny.
  INSTALLMENT_METHODS = %w[boleto cartao].freeze
  MAX_INSTALLMENTS = 12

  STATUS_LABELS = {
    'aberto' => 'Aberto', 'aprovado' => 'Aprovado', 'preparando_envio' => 'Preparando Envio',
    'faturado' => 'Faturado', 'pronto_para_envio' => 'Pronto para Envio', 'enviado' => 'Enviado',
    'nao_entregue' => 'Não Entregue', 'dados_incompletos' => 'Dados Incompletos',
    'cancelado' => 'Cancelado'
  }.freeze

  validates :freight_service, inclusion: { in: FREIGHT_SERVICES }, allow_blank: true
  validates :freight_service, inclusion: { in: SALE_FREIGHT_SERVICES, message: 'do atacado é só SEDEX ou SEDEX 12' },
                              allow_blank: true, if: -> { sale? && freight_service_changed? }
  validates :freight_service, inclusion: { in: [STOCK_TRANSFER_SEDEX], message: 'do abastecimento é só SEDEX' },
                              allow_blank: true, if: -> { stock_transfer? && freight_service_changed? }
  # Abastecimento por transportadora não leva serviço de frete (senão viraria SEDEX).
  before_validation(if: :stock_transfer?) { self.freight_service = nil if carrier_id.present? }
  validates :payment_method, inclusion: { in: PAYMENT_METHODS.keys }, allow_blank: true
  # Exigida no formulário do atacado e no envio ao Tiny (require_payment); pedidos já enviados ao Tiny
  # antes deste campo existir continuam editáveis sem ele.
  attr_accessor :require_payment
  validates :payment_method, presence: true, if: -> { require_payment && sale? && tiny_reference_id.blank? }
  validates :order_discount_type, inclusion: { in: DISCOUNT_TYPES.keys }
  validates :order_discount, numericality: { greater_than_or_equal_to: 0 }
  validates :order_discount, numericality: { less_than_or_equal_to: 100, message: 'em porcentagem vai até 100%' }, if: :percent_discount?
  validate :discount_within_items_total
  validates :payment_terms, format: { with: /\A\d{1,3}(\s+\d{1,3})*\z/, message: 'deve ter só os dias de cada parcela, separados por espaço (ex.: 30 60 90)' },
                            allow_blank: true
  validate :payment_terms_fit

  # Retirada: o cliente busca no galpão, sem serviço de frete, transportadora nem valor de frete.
  # Frete da tabela: o valor sai da faixa do valor do pedido (Tabela de frete do atacado).
  before_validation :apply_shipping_mode, if: :sale?

  # PIX (ou sem forma) é à vista: sem parcelas. Vírgulas e barras viram espaço ("30/60/90" => "30 60 90").
  before_validation do
    self.payment_terms = INSTALLMENT_METHODS.include?(payment_method) ? payment_terms.to_s.tr(',;/', '   ').squish.presence : nil
  end
  validates :client, presence: true, if: :sale?
  validates :transfer_location, presence: true, if: :stock_transfer?
  # Mão própria: os Correios só entregam para o destinatário nomeado, que é quem recebe na loja.
  # Abastecimentos já enviados antes deste campo existir continuam editáveis sem ele.
  validates :receiver_name, presence: true, if: -> { hand_delivery? && tiny_reference_id.blank? }
  # Vários responsáveis são guardados juntos, separados por vírgula.
  validates :receiver_name, length: { maximum: 255 }
  validates :shipping_street, :shipping_number, :shipping_neighbourhood, :shipping_city,
            :shipping_state, :shipping_zip, presence: true, if: :different_shipping_address?
  validate :must_have_items

  scope :recent, -> { order(created_at: :desc) }
  # Pedidos que rodam no Log02 direto do Honey (nunca foram ao Tiny).
  scope :honey_flow, -> { where(tiny_reference_id: [nil, '']).where.not(transfer_direction: transfer_directions[:b2c_to_b2b]) }
  # Ainda não viraram pedido no Correios: reservam o estoque do Log02.
  scope :reserving_stock, -> { honey_flow.where(correios_order_id: nil, log_ignored: false).where.not(status: :cancelado) }

  # Filas do Log02 depois da criação no Correios. Pedido já no Correios com log_ignored foi concluído à mão: sai das duas.
  scope :waiting_xml, -> { honey_flow.where.not(correios_order_id: nil).where(xml_sent_at: nil, log_ignored: false).where.not(status: :cancelado) }
  # Enviado sem código é o que foi por transportadora (sem rastreio dos Correios): também sai da fila.
  scope :waiting_tracking, -> { honey_flow.where.not(xml_sent_at: nil).where(tracking_code: [nil, ''], log_ignored: false).where.not(status: %i[cancelado enviado]) }

  # B2C → B2B reserva o estoque B2C até as duas notas de produção saírem (status faturado).
  scope :reserving_b2c_stock, -> { b2c_to_b2b.where(tiny_reference_id: [nil, '']).where.not(status: %i[cancelado faturado enviado]) }

  # Prefixo das reservas e do número no Correios dos pedidos do Honey (os ids do Tiny têm 9 dígitos começando em 9).
  RESERVATION_PREFIX = 'H'.freeze

  LOG_STAGES = {
    'review' => ['Para aprovar', 'Esperando alguém aprovar em Log02 › Pedidos p/ Aprovar.'],
    'ignored' => ['Ignorado', 'Não segue para o Correios. Dá para aprovar depois.'],
    'creation' => ['Criação no Correios', 'Aprovado: entra no Correios na próxima rodada da criação.'],
    'invoice' => ['NF-e e XML', 'Criado no Correios: falta emitir a NF-e no Honey e enviar o XML.'],
    'tracking' => ['Rastreio', 'XML enviado: esperando o Correios liberar o código de rastreio.'],
    'shipped' => ['Enviado', 'Com código de rastreio.'],
    'carrier' => ['Enviado por transportadora', 'XML enviado. Vai por transportadora: o Correios só dá rastreio para SEDEX (39888) e PAC (39870).'],
    'canceled' => ['Cancelado', 'Cancelado.'],
    'completed' => ['Concluído à mão', 'Tirado da fila à mão: o Honey não envia o XML nem busca o rastreio.'],
    'notes_only' => ['Só notas fiscais', 'B2C → B2B: não vai ao Correios, só precisa da nota de transferência e da de remessa.']
  }.freeze

  # Pedido sem nota fiscal ativa pode ser excluído. Se já está no Tiny como pedido, a exclusão cancela o
  # pedido lá antes (a API do Tiny não exclui pedido); o abastecimento antigo, que virou nota fiscal no
  # Tiny, não pode ser excluído por aqui.
  # Pedido do Honey que já virou pedido no Correios só sai se a nota dele foi cancelada; os antigos do Tiny
  # seguem a regra de antes. A lista passa os dois sinais já calculados para não consultar pedido a pedido.
  def deletable?(active_note: FiscalNote.active_for?(self), canceled_note: nil)
    return false if active_note
    return false unless tiny_reference_id.blank? || tiny_order?
    return true unless correios_blocked?

    canceled_note.nil? ? fiscal_notes.cancelada.exists? : canceled_note
  end

  # Já virou pedido no Correios (fluxo do Honey): sem nota cancelada, não pode ser excluído.
  def correios_blocked?
    honey_flow? && correios_order_id.present?
  end

  def honey_flow?
    tiny_reference_id.blank? && !b2c_to_b2b?
  end

  # Transferência B2B → B2C que já passou da nota (ou que veio do Tiny) e ainda não terminou: dá para concluir à
  # mão (Concluir na lista), já que a entrega dentro do galpão nem sempre gera rastreio.
  COMPLETABLE_STATUSES = %w[faturado pronto_para_envio nao_entregue].freeze
  def completable?
    return false unless b2c_transfer? && b2b_to_b2c?
    return false if cancelado? || enviado?

    tiny_reference_id.present? || COMPLETABLE_STATUSES.include?(status)
  end

  # Conclui a transferência (fica Concluída, o status enviado) e tira o pedido das filas do Log02 (XML e rastreio).
  def complete!
    update_columns(status: self.class.statuses[:enviado], log_ignored: log_ignored || honey_flow?, updated_at: Time.current)
  end

  # Pedidos com a nota de remessa além da nota principal: o abastecimento e a transferência B2C, nos dois sentidos.
  def remessa_note?
    stock_transfer? || b2c_transfer?
  end

  # Origem da reserva deste pedido na escadinha (StockReservationPriority).
  def reservation_source
    return 'b2c_to_b2b' if b2c_to_b2b?

    kind
  end

  # B2C → B2B não tem etapas no Correios: fica faturado com as duas notas de produção autorizadas.
  def sync_notes_only_status!
    return if !b2c_to_b2b? || cancelado?

    roles = fiscal_notes.producao.autorizada.distinct.pluck(:role)
    status = roles.include?(nil) && roles.include?('remessa') ? :faturado : :aberto
    update_columns(status: self.class.statuses[status], updated_at: Time.current)
    HoneyB2bLog.sync_reservations!
  end

  def reservation_key
    "#{RESERVATION_PREFIX}#{id}"
  end

  # Número do pedido no Correios: 9 dígitos, como os ids do Tiny, começando em 1 para não colidir com eles.
  def correios_number
    format('1%08d', id)
  end

  def log_stage
    return 'canceled' if cancelado?
    return 'notes_only' if b2c_to_b2b?
    return 'shipped' if tracking_code.present?
    return 'completed' if correios_order_id.present? && log_ignored?
    return 'carrier' if xml_sent_at.present? && enviado?
    return 'tracking' if xml_sent_at.present?
    return 'invoice' if correios_order_id.present?
    return 'ignored' if log_ignored?

    aprovado? ? 'creation' : 'review'
  end

  # Vira pedido de venda no Tiny (pedido.incluir), com situação sincronizada e cancelável por lá.
  # Todos os tipos viram pedido, menos o abastecimento antigo, que virou nota fiscal direto.
  def tiny_order?
    !legacy_invoice?
  end

  # Abastecimentos enviados antes de virarem pedido foram criados como nota fiscal no Tiny: o
  # tiny_reference_id deles é o número da nota (igual ao tiny_reference_number). Num pedido o id
  # do Tiny nunca é igual ao número.
  def legacy_invoice?
    stock_transfer? && tiny_reference_id.present? && tiny_reference_id.to_s == tiny_reference_number.to_s
  end

  def items_total
    b2b_order_items.reject(&:marked_for_destruction?).sum(&:line_total)
  end

  def percent_discount?
    order_discount_type == 'percent'
  end

  # Desconto livre do pedido em reais (a porcentagem incide sobre o total dos itens).
  def discount_amount
    value = order_discount.to_d
    amount = percent_discount? ? (items_total.to_d * value / 100) : value
    [amount.round(2), items_total.to_d].min
  end

  # Total dos produtos já com o desconto do pedido (o frete fica à parte).
  def total
    items_total.to_d - discount_amount
  end

  def payment_label
    PAYMENT_METHODS[payment_method]
  end

  # PIX e cartão contam como pagos na criação do pedido; boleto (ou sem forma) é pago parcela por parcela.
  def paid_on_creation?
    %w[pix cartao].include?(payment_method)
  end

  # Quanto entrou na criação (PIX/cartão): o total menos parcelas de boleto já pagas antes de trocar a forma, que
  # contam no mês da baixa delas. Assim nada é contado duas vezes.
  def creation_paid_amount
    return BigDecimal('0') unless paid_on_creation?

    [grand_total - payments.select(&:paid?).sum(&:amount), BigDecimal('0')].max
  end

  # Nome do consultor: o do cadastro ou, sem cadastro, o que foi digitado no pedido.
  def consultant_label
    consultant&.name || salesperson_name.presence
  end

  # Consultor só com o nome digitado: o financeiro ainda precisa cadastrar ou vincular.
  def consultant_pending?
    consultant_id.nil? && salesperson_name.present?
  end

  # Total a receber: produtos com o desconto do pedido + frete.
  def grand_total
    total + freight_value.to_d
  end

  def installment_days
    payment_terms.to_s.split.map(&:to_i)
  end

  # Parcelas iguais (a última fica com a sobra dos centavos), vencendo a partir da data do pedido.
  def installments
    days = installment_days
    return [] if days.empty?

    base = (created_at || Time.current).to_date
    value = (grand_total / days.size).floor(2)
    days.each_with_index.map do |d, i|
      amount = i == days.size - 1 ? grand_total - value * (days.size - 1) : value
      { number: i + 1, days: d, date: base + d, value: amount }
    end
  end

  # "Boleto 3x (30 60 90)", "Cartão 1x (30)" ou só "PIX".
  def payment_description
    return payment_label if payment_label.nil? || installment_days.empty?

    "#{payment_label} #{installment_days.size}x (#{payment_terms})"
  end

  # Abastecimento: por transportadora (carrier_id), por SEDEX normal (freight_service preenchido, sem
  # transportadora) ou, sem nenhum dos dois, por SEDEX com mão própria (o padrão, e o dos pedidos antigos).
  def hand_delivery?
    stock_transfer? && carrier_id.blank? && freight_service.blank?
  end

  def stock_transfer_by_sedex?
    stock_transfer? && carrier_id.blank? && freight_service.present?
  end

  # "SEDEX · Mão Própria", "SEDEX" ou "Transportadora · Nome".
  def stock_delivery_label
    return 'SEDEX · Mão Própria' if hand_delivery?
    return 'SEDEX' if stock_transfer_by_sedex?

    "Transportadora · #{carrier&.name}"
  end

  def stock_transfer_by_carrier?
    stock_transfer? && carrier_id.present?
  end

  # "Correios Log", "Correios Log · SEDEX 12", "Transportadora · Nome" ou "Retirada" (atacado).
  def shipping_label
    return 'Retirada' if pickup?
    return "Transportadora · #{carrier&.name}" if carrier_id.present? && freight_service.blank?

    return 'Correios Log · SEDEX 12' if freight_service == SEDEX_12

    freight_service.present? ? 'Correios Log' : nil
  end

  # A nota de produção que impede mudar os dados da NF-e: autorizada, assinada (indo à SEFAZ) ou sem resposta
  # (precisa ser consultada com o mesmo XML). Rejeitada ou excluída libera para corrigir e emitir de novo.
  # Destinatário da nota de remessa: o deste pedido ou, sem ele, o padrão das configurações do tipo do pedido.
  def remessa_recipient_data
    B2bSetting.normalize_recipient(remessa_recipient.presence || B2bSetting.current.remessa_recipient_data(self))
  end

  def nf_details_lock
    fiscal_notes.principal.where(environment: :producao, status: %i[rascunho assinada autorizada erro]).order(:id).last
  end

  # Chave de acesso de 44 dígitos com o dígito verificador certo (módulo 11, pesos 2 a 9).
  def self.valid_nfe_key?(key)
    return false unless key.to_s.match?(/\A\d{44}\z/)

    sum = key[0, 43].chars.map(&:to_i).reverse.each_with_index.sum { |d, i| d * (2 + (i % 8)) }
    rest = sum % 11
    (rest < 2 ? 0 : 11 - rest) == key[43].to_i
  end

  private

  def normalize_nfe_keys
    self.original_nfe_key = original_nfe_key.to_s.gsub(/\D/, '').presence
    self.return_nfe_key = return_nfe_key.to_s.gsub(/\D/, '').presence
  end

  def nfe_keys_are_valid
    { original_nfe_key: 'da NF-e original', return_nfe_key: 'da NF-e de devolução' }.each do |attr, label|
      value = self[attr]
      errors.add(attr, "#{label} inválida: confira os 44 dígitos") if value.present? && !self.class.valid_nfe_key?(value)
    end
  end

  def apply_shipping_mode
    if pickup?
      self.freight_service = nil
      self.carrier_id = nil
      self.fixed_freight = false
      self.freight_value = 0
    elsif fixed_freight? && correios_order_id.blank?
      self.freight_value = B2bFreightRate.price_for(total)
    end
  end

  def must_have_items
    errors.add(:base, 'Pedido precisa ter pelo menos um item') if b2b_order_items.reject(&:marked_for_destruction?).empty?
  end

  def match_consultant
    name = salesperson_name.to_s.squish
    self.consultant = name.present? ? Consultant.find_by('LOWER(name) = ?', name.downcase) : nil
    self.salesperson_name = consultant&.name || name.presence
  end

  def sync_payments
    Finance::PaymentSchedule.call(self)
  end

  def payment_terms_fit
    days = installment_days
    return if days.empty?

    errors.add(:payment_terms, "aceita até #{MAX_INSTALLMENTS} parcelas") if days.size > MAX_INSTALLMENTS
    errors.add(:payment_terms, 'deve ter os dias em ordem crescente, sem repetir') unless days.each_cons(2).all? { |a, b| b > a }
  end

  def discount_within_items_total
    return if percent_discount? || order_discount.to_d <= items_total.to_d

    errors.add(:order_discount, 'não pode ser maior que o total dos itens')
  end
end
