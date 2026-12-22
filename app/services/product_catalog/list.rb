# frozen_string_literal: true

module ProductCatalog
  class List
    # As mesmas regras servem aos filtros, contadores e avisos por célula.
    # A busca de duplicados deve enxergar inclusive SKUs fora da página e da busca.
    DUPLICATES = <<~SQL.squish.freeze
      LEFT JOIN (SELECT TRIM(sku) AS code FROM products
                 WHERE TRIM(sku) <> '' GROUP BY TRIM(sku) HAVING COUNT(*) > 1) duplicates
      ON duplicates.code = TRIM(products.sku)
    SQL
    AMOUNT = "'^[0-9]+([.,][0-9]+)?$'"
    ISSUES = {
      'sku' => ['Sem SKU', "COALESCE(TRIM(sku), '') = ''"],
      'duplicate' => ['SKU duplicado', 'duplicates.code IS NOT NULL'],
      'shopify_product_name' => ['Sem nome', "COALESCE(TRIM(shopify_product_name), '') = ''"],
      'price' => ['Preço ausente ou inválido', "COALESCE(price, '') NOT REGEXP #{AMOUNT} OR price NOT REGEXP '[1-9]'"],
      'cost' => ['Custo ausente ou inválido', "COALESCE(cost, '') NOT REGEXP #{AMOUNT} OR cost NOT REGEXP '[1-9]'"],
      'compare_at_price' => ['Revisar preço de comparação', <<~SQL.squish],
        COALESCE(compare_at_price, '') <> '' AND (compare_at_price NOT REGEXP #{AMOUNT} OR
        CAST(REPLACE(compare_at_price, ',', '.') AS DECIMAL(20, 4)) <= CAST(REPLACE(price, ',', '.') AS DECIMAL(20, 4)))
      SQL
      'ncm' => ['NCM ausente ou inválido', "COALESCE(ncm, '') NOT REGEXP '^[0-9]{8}$'"],
      'cest' => ['CEST inválido', "COALESCE(cest, '') <> '' AND cest NOT REGEXP '^[0-9]{7}$'"],
      'image_url' => ['Sem imagem', "COALESCE(TRIM(image_url), '') = ''"],
      'links' => ['Vínculo Shopify incompleto', LINKS.map { |k| "COALESCE(#{k}, '') NOT REGEXP '^[1-9][0-9]*$'" }.join(' OR ')]
    }.freeze
    ANY_ISSUE = ISSUES.values.map { |_, sql| "(#{sql})" }.join(' OR ').freeze
    FILTERS = { 'pending' => 'Com pendências', **ISSUES.transform_values(&:first) }.freeze

    attr_reader :query, :filter, :page, :pages, :total, :pending, :count, :rows

    def initialize(params)
      @query = params[:q].to_s.strip.first(100)
      @filter = params[:issue].to_s.presence_in(FILTERS.keys)
      scope = Product.joins(DUPLICATES)
      if query.present?
        fields = %w[sku shopify_product_name vendor tags shopify_product_id shopify_variant_id]
        scope = scope.where(fields.map { |k| "#{k} LIKE :term" }.join(' OR '), term: "%#{Product.sanitize_sql_like(query)}%")
      end

      condition = filter == 'pending' ? ANY_ISSUE : ISSUES.dig(filter, 1)
      @total, @pending = scope.pick(Arel.sql('COUNT(*)'), Arel.sql("COUNT(CASE WHEN #{ANY_ISSUE} THEN 1 END)"))
      scope = scope.where(condition) if condition
      @count = filter.nil? ? total : (filter == 'pending' ? pending : scope.count)
      @pages = [(count.to_f / PAGE_SIZE).ceil, 1].max
      @page = params[:page].to_i.clamp(1, pages)
      flags = ISSUES.map { |k, (_, sql)| "CASE WHEN #{sql} THEN 1 ELSE 0 END AS issue_#{k}" }
      @rows = scope.select('products.*', *flags).order(:sku, :id).offset((page - 1) * PAGE_SIZE).limit(PAGE_SIZE)
    end

    def issues(product)
      ISSUES.keys.select { |k| product["issue_#{k}"] == 1 }
    end
  end
end
