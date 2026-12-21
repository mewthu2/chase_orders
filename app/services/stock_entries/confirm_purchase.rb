module StockEntries
  class ConfirmPurchase
    class Error < StandardError; end

    def initialize(entry, user:, revision:)
      @entry = entry
      @user = user
      @revision = revision
    end

    def call
      # O armazenamento do XML pode ser remoto. A identidade do arquivo é reconferida sob a trava.
      xml = InvoiceXml.new(@entry)
      xml.document
      @entry.with_lock do
        # Serializar notas distintas com variantes comuns antes de consultar a última compra.
        ids = StockEntryItemLink.for_entry(@entry).lock.pluck(:product_id).compact.uniq
        Product.where(id: ids).order(:id).lock.pluck(:id)
        next @entry.confirmation if @entry.confirmation

        raise Error, 'O XML mudou. Confira a nota novamente.' unless @entry.xml.blob&.id == xml.blob_id

        ActiveRecord::Associations::Preloader.new(records: [@entry], associations: { items: { catalog_link: :product } }).call
        preview = CatalogPreview.new(@entry, xml:)
        issue = preview.review_issue
        raise Error, issue if issue
        raise Error, 'Os vínculos ou os dados do catálogo mudaram. Confira a prévia novamente.' unless @revision == preview.revision

        receipt = @entry.create_confirmation!(user: @user, issued_at: @entry.issued_at)
        preview.rows.each { |row| apply!(receipt, row) }
        receipt
      end
    end

    private

    def apply!(receipt, row)
      product = row.fetch(:product)
      previous_cost = product.cost
      previous_ncm = product.ncm
      changes = { cost: row[:cost_value], ncm: row[:ncm_value] }.compact
      product.update!(changes) if changes.any?
      receipt.product_changes.create!(
        product:, sku: product.sku, quantity: row.fetch(:quantity), invoice_cost: row.fetch(:price),
        previous_cost:, resulting_cost: product.cost, previous_ncm:, resulting_ncm: product.ncm,
        ncm_note: row.fetch(:ncm), newer_entry_id: row.dig(:newer, :entry_id)
      )
    end
  end
end
