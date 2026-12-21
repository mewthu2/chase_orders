# Uma NF-e de saída por devolução. As linhas guardam os valores efetivos por ID da linha
# de entrada, inclusive centavos de rateio. Um mesmo cProd pode aparecer várias vezes.
class SupplierReturn < ApplicationRecord
  ISSUER_CNPJ = '25405327000255'.freeze
  REASONS = ['Defeito', 'Produto incorreto', 'Divergência de quantidade', 'Avaria no transporte', 'Outro'].freeze
  FREIGHT = { '0' => 'Por conta da 0002', '1' => 'Por conta do fornecedor', '2' => 'Por conta de terceiros',
              '3' => 'Transporte próprio da 0002', '4' => 'Transporte próprio do fornecedor', '9' => 'Sem transporte' }.freeze

  belongs_to :stock_entry
  belongs_to :fiscal_note
  belongs_to :user, optional: true
  validates :reason, presence: true, length: { maximum: 240 }
  validates :lines, presence: true

  # A tela fiscal e a de logística compartilham a mesma transição. Uma consulta
  # tardia não pode reativar uma nota cujo saldo já foi liberado.
  def submit!(consult: false)
    note = fiscal_note
    # Confirmar a saída de rascunho antes da chamada externa. Se o processo cair
    # depois do envio, a nota continua reservada e pode ser consultada pela chave.
    unless consult
      note.with_lock do
        raise Nfe::Transmitter::Error, note.company.production_block_message if note.production_blocked?
        raise Nfe::Transmitter::Error, 'Consulte a SEFAZ antes de reenviar.' if note.erro?
        unless note.company_id == stock_entry.company_id && self.class.eligible?(stock_entry) &&
               note.company.ready_to_issue? && self.class.natures(note.company).include?(note.nature)
          raise Nfe::Transmitter::Error, 'Confira a entrada, a empresa 0002, o certificado e a natureza de devolução.'
        end
        note.assinada! if note.emittable?
      end
    end

    note.with_lock do
      if consult
        raise Nfe::Transmitter::Error, 'A nota não aguarda consulta.' unless note.erro? || note.assinada?
      elsif !note.assinada?
        raise Nfe::Transmitter::Error, 'Esta nota não aguarda emissão.'
      end
      Nfe::Transmitter.call(note, consult:)
    end
    note
  end

  def self.entries
    StockEntry.joins(:company).where(companies: { cnpj: ISSUER_CNPJ }, recipient_cnpj: ISSUER_CNPJ, authorized: true)
              .where.not('stock_entries.supplier_cnpj LIKE ?', "#{ISSUER_CNPJ.first(8)}%")
  end

  def self.eligible?(entry)
    entry.authorized? && entry.recipient_cnpj == ISSUER_CNPJ && entry.company&.cnpj == ISSUER_CNPJ &&
      entry.supplier_cnpj.present? && !entry.supplier_cnpj.start_with?(ISSUER_CNPJ.first(8))
  end

  def self.natures(company)
    company.available_natures.active.where(purpose: 4).includes(:icms_exceptions).ordered.select do |nature|
      nature.compatible_with?(company)
    end
  end

  def self.search(scope, text)
    term = "%#{sanitize_sql_like(text.strip.delete_prefix('#'))}%"
    digits = text.gsub(/\D/, '')
    items = StockEntryItem.left_joins(catalog_link: :product)
                          .where('stock_entry_items.sku LIKE :q OR stock_entry_items.description LIKE :q OR
                                  stock_entry_items.ean LIKE :q OR products.sku LIKE :q', q: term)
    scope.where('stock_entries.supplier_name LIKE :q OR stock_entries.number LIKE :q', q: term)
         .or(scope.where(id: items.select('stock_entry_items.stock_entry_id')))
         .or(scope.where(supplier_cnpj: digits)).or(scope.where(access_key: digits))
  end
end
