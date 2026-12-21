module StockEntries
  # A prévia e a confirmação usam a mesma decisão por variante. Somente a confirmação grava.
  class CatalogPreview
    PIECES = %w[UN UND UNID PC PCS PÇ PÇS PECA PECAS PEÇA PEÇAS].freeze
    attr_reader :rows, :pending, :ignored

    def initialize(entry, xml: InvoiceXml.new(entry))
      @entry = entry
      @xml = xml
      @pending = entry.items.count { |i| !i.catalog_link || i.catalog_link.manual_pending? }
      @ignored = entry.items.count { |i| i.catalog_link&.ignored_reason.present? }
      grouped = entry.items.select { |i| i.catalog_link&.product_id }.group_by { |i| i.catalog_link.product }
      history = later_purchases(grouped.keys.map(&:id))
      @rows = grouped.map do |product, items|
        issue = price_issue(product, items)
        quantity = items.sum(&:quantity)
        price = (items.sum { |i| i.unit_price * i.quantity } / quantity).round(6) unless issue
        ncm, ncm_value = ncm_preview(product, items)
        newer = history[product.id]
        current = BigDecimal(product.cost.to_s.tr(',', '.'), exception: false)
        cost_value = price && !newer && current != price ? price.to_s('F') : nil
        { product:, items:, quantity:, price:, issue:, ncm:, ncm_value:, newer:, cost_value: }
      end
    end

    # Inclui os valores de catálogo pois há integrações que usam update_columns sem tocar updated_at.
    def revision
      items = @entry.items.map { |i| [i.cache_key_with_version, i.catalog_link&.cache_key_with_version] }
      products = rows.map do |row|
        p = row[:product]
        [p.id, p.sku, p.cost, p.ncm, p.commercial_unit, row[:price], row[:ncm_value], row[:newer]&.fetch(:entry_id)]
      end
      Digest::SHA256.hexdigest([@entry.id, @entry.access_key, @entry.issued_at, @xml.blob_id, items, products].to_json)
    end

    def review_issue
      return 'Vincule os itens pendentes ou indique por que estão fora do catálogo.' if pending.positive?
      return 'Vincule ao menos uma variante para confirmar a compra.' if rows.empty?
      return 'Confira as linhas com preço, quantidade ou unidade incompatível.' if rows.any? { |r| r[:issue] }
      return 'Falta a data de emissão da nota.' unless @entry.issued_at
      return 'Falta o XML original com protocolo de autorização.' unless @entry.authorized? && @entry.xml.attached?
      return 'Confira a NF-e de produção, sua data e o protocolo de autorização da mesma chave.' unless valid_document?
      return 'Há duas compras do mesmo produto com a mesma data e hora de emissão. Revise as notas antes de confirmar.' if rows.any? { |r| r.dig(:newer, :tie) }
      return 'O SKU vinculado automaticamente mudou. Reveja o vínculo.' if automatic_sku_changed?
    end

    private

    def automatic_sku_changed?
      codes = @xml.codes_by_position
      @entry.items.any? { |i| i.catalog_link&.automatic? && codes[i.position] != i.catalog_link.product.sku }
    end

    # Entradas sem protocolo continuam disponíveis para conferência manual.
    def valid_document?
      doc = @xml.document
      return false unless doc

      ns = XmlImport::NS
      inf = doc.at_xpath('/n:nfeProc/n:NFe/n:infNFe', ns)
      protocol = doc.at_xpath('/n:nfeProc/n:protNFe/n:infProt', ns)
      date = inf&.at_xpath('n:ide/n:dhEmi', ns)&.text
      inf && protocol && inf['Id'] == "NFe#{@entry.access_key}" && date.present? &&
        Time.zone.iso8601(date).to_i == @entry.issued_at.to_i &&
        inf.at_xpath('n:ide/n:tpAmb', ns)&.text == '1' && inf.at_xpath('n:ide/n:finNFe', ns)&.text == '1' &&
        protocol.at_xpath('n:chNFe', ns)&.text == @entry.access_key && protocol.at_xpath('n:nProt', ns)&.text.present? &&
        protocol.at_xpath('n:tpAmb', ns)&.text == '1' &&
        %w[100 150].include?(protocol.at_xpath('n:cStat', ns)&.text)
    rescue ArgumentError
      false
    end

    def price_issue(product, items)
      return 'Preço ou quantidade inválidos' if items.any? { |i| !i.unit_price.positive? || !i.quantity.positive? }
      return 'Revisar unidade ou grade' unless items.all? { |i| unit(i.unit) == unit(product.commercial_unit) && i.unit.present? }
      return 'Quantidade fracionada de peças' if unit(product.commercial_unit) == 'UN' && items.any? { |i| !i.quantity.frac.zero? }
      return 'Total da linha divergente' if items.any? { |i| ((i.unit_price * i.quantity).round(2) - i.total).abs > 0.01.to_d }
    end

    def unit(value)
      code = value.to_s.strip.upcase
      PIECES.include?(code) ? 'UN' : code
    end

    def ncm_preview(product, items)
      values = items.map { |i| i.ncm.to_s.strip }.uniq
      candidate = values.first
      if product.ncm.present?
        return [values == [product.ncm] ? 'Manter cadastro' : 'Manter cadastro · conferir divergência', nil]
      end
      return ['Revisar NCMs divergentes', nil] unless values.one?
      return ['Revisar NCM ausente ou inválido', nil] unless candidate.match?(/\A\d{8}\z/) && candidate != '00000000'

      ["Preencher #{candidate}", candidate]
    end

    # Usa a data do XML da compra confirmada, inclusive se o preço não precisou mudar.
    def later_purchases(ids)
      return {} if ids.empty? || !@entry.issued_at

      history = {}
      purchases = StockEntryProductChange.joins(stock_entry_confirmation: :stock_entry)
                                         .where(product_id: ids).where.not(stock_entries: { id: @entry.id })
                                         .where(stock_entry_confirmations: { issued_at: @entry.issued_at.. })
                                         .order('stock_entry_confirmations.issued_at DESC')
                                         .pluck(:product_id, 'stock_entries.id', 'stock_entries.number', 'stock_entry_confirmations.issued_at')
      purchases.each do |id, entry_id, number, date|
        history[id] ||= { entry_id:, number:, date:, tie: date == @entry.issued_at }
      end
      history
    end
  end
end
