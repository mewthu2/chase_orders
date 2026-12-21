# Empresa emissora de NF-e. Guarda os dados fiscais e o certificado digital A1
# (arquivo .pfx no Bucketeer via Active Storage; senha criptografada).
class Company < ApplicationRecord
  STATES = { 'AC' => '12', 'AL' => '27', 'AP' => '16', 'AM' => '13', 'BA' => '29', 'CE' => '23', 'DF' => '53',
             'ES' => '32', 'GO' => '52', 'MA' => '21', 'MT' => '51', 'MS' => '50', 'MG' => '31', 'PA' => '15',
             'PB' => '25', 'PR' => '41', 'PE' => '26', 'PI' => '22', 'RJ' => '33', 'RN' => '24', 'RS' => '43',
             'RO' => '11', 'RR' => '14', 'SC' => '42', 'SP' => '35', 'SE' => '28', 'TO' => '17' }.freeze
  TAX_REGIMES = { 1 => 'Simples Nacional', 2 => 'Simples Nacional - excesso de sublimite', 3 => 'Regime Normal' }.freeze
  EXPIRING_DAYS = 30

  enum :environment, { producao: 1, homologacao: 2 }

  has_many :fiscal_notes, dependent: :restrict_with_error
  has_many :operation_natures, dependent: :destroy
  # Naturezas que a empresa pode usar na emissão (podem ter sido criadas em outra empresa).
  has_many :nature_links, class_name: 'CompanyOperationNature', dependent: :destroy
  has_many :available_natures, through: :nature_links, source: :operation_nature
  # A loja da empresa: na Transferência Interna, emite as notas das remessas que saem dela e recebe as que chegam.
  has_one :location, dependent: :nullify
  after_save :apply_location, if: -> { defined?(@location_choice) }
  # Natureza da NF-e da Transferência Interna (Transferência de Estoque → Configurações); sem ela, a padrão.
  belongs_to :internal_transfer_nature, class_name: 'OperationNature', optional: true
  has_one_attached :certificate
  encrypts :certificate_password

  # Arquivo .pfx recebido do formulário (não persistido; vai para o Active Storage).
  attr_accessor :certificate_file

  before_validation :normalize_cnpj
  validate :cnpj_checksum
  validate :certificate_matches_company

  validates :legal_name, :street, :number, :neighbourhood, :city, :city_ibge_code, :zip, presence: true
  validates :cnpj, presence: true, uniqueness: true
  validates :state, inclusion: { in: STATES.keys }
  validates :tax_regime, inclusion: { in: TAX_REGIMES.keys }
  validates :nfe_series, numericality: { only_integer: true, greater_than: 0 }
  validate :valid_nfe_numbers
  validates :cfop_sale_in_state, :cfop_sale_out_of_state, :cfop_transfer_in_state, :cfop_transfer_out_of_state,
            format: { with: /\A\d{4}\z/, message: 'deve ter 4 dígitos' }

  scope :active, -> { where(active: true) }
  scope :ready_to_issue, -> { active.where('certificate_expires_at > ?', Time.current) }

  def location_id
    defined?(@location_choice) ? @location_choice : location&.id
  end

  # Escolha do formulário (vazio = nenhuma loja). Uma loja só tem uma empresa: escolher aqui tira ela da anterior.
  def location_id=(value)
    @location_choice = value.presence&.to_i
  end

  def cnpj_formatted
    Nfe::Cnpj.format(cnpj)
  end

  # Nas seleções as filiais têm o mesmo nome: o CNPJ e a cidade/UF é que distinguem.
  # Natureza que a nota da Transferência Interna usa: a escolhida nas Configurações (se ainda servir para a
  # empresa) ou a de transferência padrão dela.
  def internal_transfer_nature_for_notes
    chosen = internal_transfer_nature
    return chosen if chosen&.active? && chosen.transfer? && chosen.compatible_with?(self) && available_natures.exists?(chosen.id)

    OperationNature.default_for(self, :transfer)
  end

  def selection_label
    "#{trade_name.presence || legal_name} · CNPJ #{cnpj_formatted} · #{city}/#{state}"
  end

  def state_code
    STATES[state]
  end

  def certificate_status
    return :missing unless certificate.attached? && certificate_expires_at
    return :expired if certificate_expires_at < Time.current
    return :expiring if certificate_expires_at < EXPIRING_DAYS.days.from_now

    :valid
  end

  def ready_to_issue?
    active? && %i[valid expiring].include?(certificate_status)
  end

  # Cada ambiente tem a sua numeração; sem ambiente, vale o que a empresa está usando agora.
  def current_nfe_number(env = environment)
    env.to_s == 'homologacao' ? next_nfe_number_homologation : next_nfe_number
  end

  def change_next_nfe_number(number)
    if number.to_s == current_nfe_number.to_s
      errors.add(:base, 'Informe um número diferente do atual.')
      return false
    end

    update(nfe_number_column(environment) => number)
  end

  def advance_nfe_number!(used_number, env = environment)
    update_column(nfe_number_column(env), used_number + 1)
  end

  # Devolve o número de uma nota que nunca valeu na SEFAZ (excluída sem ter sido autorizada), se ela
  # era a última emitida no ambiente: assim a próxima nota não deixa buraco na numeração.
  def release_nfe_number!(number, env)
    column = nfe_number_column(env)
    update_column(column, number) if self[column] == number + 1
  end

  def environment_label
    homologacao? ? 'Homologação' : 'Produção'
  end

  def production_block_message
    "#{trade_name.presence || legal_name} está em homologação: ligue a produção da empresa para emitir nota de produção."
  end

  def nfe_certificate
    Nfe::Certificate.new(certificate.download, certificate_password)
  end

  # Troca as naturezas vinculadas pelas escolhidas. Recusa as de regime incompatível.
  def link_natures(ids)
    natures = OperationNature.where(id: Array(ids).reject(&:blank?)).to_a
    bad = natures.reject { |n| n.compatible_with?(self) }
    if bad.any?
      errors.add(:base, "Estas naturezas não servem para o regime tributário da empresa: #{bad.map(&:description).to_sentence}.")
      return false
    end
    transaction do
      nature_links.where.not(operation_nature_id: natures.map(&:id)).destroy_all
      natures.each { |n| nature_links.find_or_create_by!(operation_nature: n) }
    end
    true
  end

  private

  def nfe_number_column(env)
    env.to_s == 'homologacao' ? :next_nfe_number_homologation : :next_nfe_number
  end

  # Mesma regra no cadastro e na tela de emissão. Verifica o valor antes da conversão para inteiro
  # e preserva a sequência inclusive quando o último número foi rejeitado por duplicidade.
  def valid_nfe_numbers
    self.class.environments.each_key do |env|
      column = nfe_number_column(env)
      unless read_attribute_before_type_cast(column).to_s.match?(/\A[1-9][0-9]{0,8}\z/)
        errors.add(:base, 'O próximo número da NF-e deve ser um inteiro de 1 a 999999999.')
        next
      end
      next unless persisted? && will_save_change_to_attribute?(column)

      last = fiscal_notes.where(environment: env, series: nfe_series).maximum(:number)
      next unless last && self[column] <= last

      label = env == 'producao' ? 'produção' : 'homologação'
      errors.add(:base, "O próximo número de #{label} deve ser maior que #{last}, último número registrado na série #{nfe_series}.")
    end
  end

  def apply_location
    Location.where(company_id: id).where.not(id: @location_choice).update_all(company_id: nil)
    Location.where(id: @location_choice).update_all(company_id: id) if @location_choice
    remove_instance_variable(:@location_choice)
    association(:location).reset
  end

  def normalize_cnpj
    self.cnpj = Nfe::Cnpj.digits(cnpj)
  end

  def cnpj_checksum
    errors.add(:cnpj, 'deve ser um CNPJ válido') if cnpj.present? && !Nfe::Cnpj.valid?(cnpj)
  end

  # Valida o certificado enviado (ou o já salvo, se só a senha mudou): senha correta,
  # não vencido e do mesmo CNPJ da empresa. Guarda validade/assunto para consulta rápida.
  def certificate_matches_company
    if certificate_file.present?
      certificate_file.rewind if certificate_file.respond_to?(:rewind)
      data = certificate_file.read
    end
    if data.nil?
      return unless persisted? && certificate.attached? && certificate_password_changed?

      data = certificate.download
    end

    return errors.add(:certificate_password, 'é obrigatória para o certificado') if certificate_password.blank?

    cert = Nfe::Certificate.new(data, certificate_password)
    return errors.add(:certificate_file, 'está vencido') if cert.expired?
    return errors.add(:certificate_file, 'pertence a outro CNPJ') if cert.cnpj != cnpj

    self.certificate_expires_at = cert.expires_at
    self.certificate_subject = cert.subject
    self.certificate_cnpj = cert.cnpj
    return unless certificate_file.present?

    self.certificate = { io: StringIO.new(data), filename: 'certificado.pfx', content_type: 'application/x-pkcs12' }
  rescue Nfe::Certificate::Error => e
    errors.add(:certificate_file, e.message)
  end

end
