module StockEntries
  # Simulação por variante. Não usa o estoque anterior nem escreve no produto ou nos dados da NF.
  class CatalogPreview
    PIECES = %w[UN UND UNID PC PCS PÇ PÇS PECA PECAS PEÇA PEÇAS].freeze
    attr_reader :rows, :pending, :ignored

    def initialize(entry)
      @entry = entry
      @pending = entry.items.count { |i| !i.catalog_link }
      @ignored = entry.items.count { |i| i.catalog_link && !i.catalog_link.product_id }
      grouped = entry.items.select { |i| i.catalog_link&.product_id }.group_by { |i| i.catalog_link.product }
      history = later_purchases(grouped.keys.map(&:id))
      @rows = grouped.map do |product, items|
        issue = price_issue(product, items)
        quantity = items.sum(&:quantity)
        price = (items.sum { |i| i.unit_price * i.quantity } / quantity).round(6) unless issue
        { product:, items:, quantity:, price:, issue:, ncm: ncm_preview(product, items), newer: history[product.id] }
      end
    end

    def review_issue
      return 'Vincule os itens pendentes ou indique por que estão fora do catálogo.' if pending.positive?
      return 'Vincule ao menos uma variante para simular a compra.' if rows.empty?
      return 'Confira as linhas com preço, quantidade ou unidade incompatível.' if rows.any? { |r| r[:issue] }
      return 'Falta a data de emissão da nota.' unless @entry.issued_at
      return 'Falta o XML original com protocolo de autorização.' unless @entry.authorized? && @entry.xml.attached?
      return 'Apenas uma NF-e normal de produção com protocolo da mesma chave pode entrar no histórico simulado.' unless valid_document?
    end

    private

    # A entrada aceita também XMLs sem protocolo. Eles permitem testar o vínculo, mas não definir a última compra.
    def valid_document?
      doc = Nokogiri::XML(@entry.xml.download) { |c| c.strict.nonet }
      ns = XmlImport::NS
      inf = doc.at_xpath('/n:nfeProc/n:NFe/n:infNFe', ns)
      protocol = doc.at_xpath('/n:nfeProc/n:protNFe/n:infProt', ns)
      inf && protocol && inf['Id'] == "NFe#{@entry.access_key}" &&
        inf.at_xpath('n:ide/n:tpAmb', ns)&.text == '1' && inf.at_xpath('n:ide/n:finNFe', ns)&.text == '1' &&
        protocol.at_xpath('n:chNFe', ns)&.text == @entry.access_key && protocol.at_xpath('n:nProt', ns)&.text.present? &&
        protocol.at_xpath('n:tpAmb', ns)&.text == '1' &&
        %w[100 150].include?(protocol.at_xpath('n:cStat', ns)&.text)
    rescue Nokogiri::XML::SyntaxError, ActiveStorage::FileNotFoundError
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
        return values == [product.ncm] ? 'Manter cadastro' : 'Manter cadastro · conferir divergência'
      end
      return 'Revisar NCMs divergentes' unless values.one?
      return 'Revisar NCM ausente ou inválido' unless candidate.match?(/\A\d{8}\z/) && candidate != '00000000'

      "Preencher #{candidate}"
    end

    # Somente outras compras revisadas nesta simulação concorrem pela data de emissão.
    def later_purchases(ids)
      return {} if ids.empty? || !@entry.issued_at

      history = {}
      purchases = StockEntryItemLink.joins(stock_entry_item: { stock_entry: :simulation })
                                    .where(product_id: ids).where.not(stock_entries: { id: @entry.id })
                                    .where('stock_entries.issued_at >= ?', @entry.issued_at)
                                    .order('stock_entries.issued_at DESC, stock_entries.id DESC')
                                    .pluck(:product_id, 'stock_entries.id', 'stock_entries.number', 'stock_entries.issued_at',
                                           'stock_entry_items.quantity', 'stock_entry_items.unit_price')
      purchases.each do |id, entry_id, number, date, qty, price|
        row = history[id] ||= { entry_id:, number:, date:, tie: date == @entry.issued_at, total: 0.to_d, quantity: 0.to_d }
        next if date < row[:date]

        if row[:entry_id] != entry_id
          row[:tie] = true
          next
        end
        row[:total] += qty * price
        row[:quantity] += qty
      end
      history.each_value { |r| r[:price] = (r[:total] / r[:quantity]).round(6) if r[:quantity].positive? && !r[:tie] }
      history
    end
  end
end
