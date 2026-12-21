module StockEntries
  class ProductMatcher
    attr_reader :codes_by_position

    def initialize(entry, xml: InvoiceXml.new(entry))
      @entry = entry
      @xml = xml
      @codes_by_position = xml.codes_by_position
      @codes = codes_by_position.values.compact_blank.uniq
    end

    # A mesma trava é usada para a edição manual e a revisão. O download do XML ocorre antes dela.
    def link_exact!(user:)
      @entry.with_lock do
        next 0 if @entry.confirmation || @entry.simulation
        next unless @xml.blob_id && @entry.xml.blob&.id == @xml.blob_id && codes_by_position.any?

        items = @entry.items.where.missing(:catalog_link).to_a
        next 0 if items.empty?

        # SKU não é indexado. Travar pela chave primária evita bloquear o catálogo inteiro.
        ids = Product.where(sku: @codes).pluck(:id)
        candidates = Product.where(id: ids).select(:id, :sku).lock.group_by(&:sku)
        links = items.filter_map do |item|
          code = codes_by_position[item.position]
          # A normalização serve apenas para conferir a posição da linha importada.
          next if code.blank? || item.sku != code.strip.upcase

          # A chave Ruby é literal mesmo se o MySQL ignorar caixa ou acentos.
          matches = candidates[code]
          next unless matches&.one?

          { stock_entry_item_id: item.id, product_id: matches.first.id, user_id: user.id, match_kind: :automatic }
        end
        StockEntryItemLink.insert_all!(links) if links.any?
        links.size
      end
    end

    def suggestions
      exact = Product.where(sku: @codes).group_by(&:sku)
      previous = remembered
      @codes.to_h do |code|
        products = (Array(previous[code]) + Array(exact[code])).uniq(&:id)
        source = if products.size > 1
                   'Conflito entre variantes'
                 elsif previous.key?(code)
                   'Vínculo do fornecedor'
                 else
                   'SKU exato'
                 end
        [code, products.any? ? { products:, source: } : nil]
      end
    end

    def self.search(query)
      return Product.none if query.blank?

      scope = Product.where.not(sku: [nil, ''])
      query.strip.first(100).split.first(8).each do |token|
        pattern = "%#{Product.sanitize_sql_like(token)}%"
        scope = scope.where('sku LIKE :q OR shopify_product_name LIKE :q OR option1 LIKE :q OR option2 LIKE :q OR option3 LIKE :q', q: pattern)
      end
      scope.order(:sku, :id).limit(20)
    end

    private

    def remembered
      return {} unless @entry.supplier_cnpj.to_s.match?(/\A(?:\d{11}|\d{14})\z/)

      StockEntryItemLink.joins(stock_entry_item: :stock_entry).includes(:stock_entry_item, :product)
                        .where(remember: true, stock_entries: { supplier_cnpj: @entry.supplier_cnpj },
                               stock_entry_items: { sku: @codes })
                        .where.not(stock_entries: { id: @entry.id })
                        .group_by { |link| link.stock_entry_item.sku }
                        .transform_values { |links| links.map(&:product).compact.uniq(&:id) }
    end
  end
end
