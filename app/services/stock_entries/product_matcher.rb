module StockEntries
  # A sugestão nunca grava o vínculo. O mesmo código pode aparecer em mais de um tamanho.
  class ProductMatcher
    def initialize(entry)
      @entry = entry
      @codes = entry.items.map(&:sku).compact_blank.uniq
    end

    def suggestions
      exact = Product.where(sku: @codes).group_by { |p| p.sku.strip.upcase }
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
