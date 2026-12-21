module Nfe
  class SupplierReturnGenerator
    class Error < StandardError; end

    def self.call(**args) = new(**args).call

    def initialize(entry:, user:, nature_id:, reason:, detail:, freight_mode:, quantities:, revision:)
      @entry, @user, @nature_id, @revision = entry, user, nature_id, revision
      @reason, @detail, @freight_mode = reason, detail.to_s.squish, freight_mode
      @quantities = quantities
    end

    def call
      # O mesmo lock da entrada serializa dois envios do formulário, inclusive devoluções parciais.
      @entry.with_lock do
        @company = Company.lock.find(@entry.company_id)
        @entry.company = @company
        raise Error, 'Só é possível devolver compras autorizadas da 0002.' unless SupplierReturn.eligible?(@entry)
        raise Error, 'Confira a situação e o certificado da empresa 0002.' unless @company.ready_to_issue?

        @balance = StockEntries::ReturnBalance.new(@entry)
        raise Error, 'Os dados mudaram. Confira o saldo e a natureza antes de gerar.' unless @revision == @balance.revision

        @nature = @balance.natures.find { |n| n.id.to_s == @nature_id.to_s }
        raise Error, 'Escolha uma natureza de devolução ativa vinculada à 0002.' unless @nature
        raise Error, 'Escolha o motivo da devolução.' unless SupplierReturn::REASONS.include?(@reason)
        raise Error, 'Descreva o motivo da devolução.' if @reason == 'Outro' && @detail.blank?
        raise Error, 'Use até 200 caracteres no detalhe.' if @detail.length > 200
        raise Error, 'Informe o responsável pelo frete.' unless SupplierReturn::FREIGHT.key?(@freight_mode)

        @invoice = StockEntries::ReturnInvoice.new(@entry, @balance, @nature)
        create_draft(selected_items)
      end
    rescue XmlBuilder::Error, Signer::Error, Certificate::Error, ActiveRecord::RecordInvalid => e
      raise Error, e.message
    end

    private

    def selected_items
      lines = @entry.items.index_by { |item| item.id.to_s }
      raise Error, 'Há itens de outra entrada.' unless @quantities.is_a?(Hash) && (@quantities.keys - lines.keys).empty?

      @amounts = {}
      items = lines.filter_map do |id, item|
        raw = @quantities[id].to_s.strip.tr(',', '.')
        next if raw.empty?
        raise Error, "Quantidade inválida na linha #{item.position}." unless raw.match?(/\A\d{1,10}(?:\.\d{1,4})?\z/)

        quantity = BigDecimal(raw)
        next if quantity.zero?
        if quantity.frac.nonzero? && item.piece?
          raise Error, "Informe peças inteiras na linha #{item.position}."
        end
        raise Error, "A quantidade supera o saldo da linha #{item.position}." if quantity > @balance.available(item)

        product, amounts = @invoice.line(item, quantity)
        @amounts[id] = amounts.transform_values { |value| value.to_s('F') }
        product
      end
      raise Error, 'Informe a quantidade a devolver em pelo menos uma linha.' if items.empty?

      items
    end

    def create_draft(items)
      issued_at = Time.current
      number = @company.current_nfe_number
      reason = [@reason, @detail.presence].compact.join(' · ')
      source = "NF-e de entrada nº #{@entry.number}, série #{@entry.series}"
      context = @invoice.states.merge(order_name: source, customer: @entry.supplier_name)
      info = ["Devolução referente à #{source}, chave #{@entry.access_key}. Motivo: #{reason}.",
              @nature.notes_for(**context)].compact.join(' | ')
      result = XmlBuilder.new(
        company: @company, recipient: @invoice.recipient, items:, number:, series: @company.nfe_series,
        issued_at:, operation_nature: @nature.description, purpose: 4, references: [@entry.access_key],
        tax: @invoice.tax, freight_mode: @freight_mode, additional_info: info, fisco_info: @nature.fisco_notes_for(**context)
      ).call
      signed = Signer.new(@company.nfe_certificate).sign(result.xml)
      note = @company.fiscal_notes.create!(
        number:, series: @company.nfe_series, issued_at:, access_key: result.access_key,
        environment: @company.environment, nature: @nature, operation_nature: @nature.description,
        cfop_summary: @invoice.cfop, payment_method: '90', status: :rascunho, total_value: result.total
      )
      @entry.supplier_returns.create!(fiscal_note: note, user: @user, reason:, lines: @amounts)
      note.xml.attach(FiscalNote.uploaded_xml(signed, "NFe#{result.access_key}.xml"))
      @company.advance_nfe_number!(number)
      note
    end
  end
end
