# frozen_string_literal: true

module ProductCatalog
  # Cada requisição cobre um produto Shopify, com várias variantes. Uma mutação
  # confirmada é gravada e auditada mesmo que a próxima seja recusada.
  class Save
    def initialize(user, gateway: ShopifyGateway.new)
      @user = user
      @gateway = gateway
      @saved = {}
    end

    def call(rows)
      raise Invalid, "Selecione até #{PAGE_SIZE} variantes." unless rows.size.between?(1, PAGE_SIZE)

      ids = rows.map { |row| positive_id(row['id']) }
      raise Invalid, 'Variante repetida.' unless ids.uniq.size == ids.size

      products = Product.where(id: ids).index_by(&:id)
      edits = rows.zip(ids).to_h do |row, id|
        product = products.fetch(id) { raise Invalid, 'Produto não encontrado.' }
        check_revision!(product, row['revision'])
        [product, normalize(product, row['changes'])]
      end
      remote = subset(edits, SHARED + VARIANT)
      shared = shared_attributes(edits)
      variants = subset(edits, VARIANT)
      if remote.any?
        raise Invalid, 'Envie um produto Shopify por vez.' unless edits.keys.map(&:shopify_product_id).uniq.one?

        remote.each_key do |product|
          positive_id(product.shopify_product_id)
          positive_id(product.shopify_variant_id)
        end
        @gateway.verify!(remote)
      end

      first = products.values.first
      siblings = shared.any? ? Product.where(shopify_product_id: first.shopify_product_id).pluck(:id) : []
      error = nil
      Product.transaction do
        # Trave por chave primária, sem bloquear o catálogo inteiro numa busca sem índice.
        @locked = Product.where(id: ids | siblings).order(:id).lock.index_by(&:id)
        products.each { |id, p| check_revision!(@locked[id], ProductCatalog.revision(p)) }
        if siblings.any? { |id| @locked[id]&.shopify_product_id != first.shopify_product_id }
          raise Invalid, 'Variantes alteradas. Recarregue a página.'
        end

        validate_batch!(edits, shared, siblings)
        begin
          if shared.any?
            confirmed = @gateway.update_shared(first, shared)
            siblings.each { |id| persist!(id, confirmed) }
          end
          if variants.any?
            @gateway.update_variants(variants).each { |p, fields| persist!(p.id, fields) }
          end
          subset(edits, FISCAL).each { |p, fields| persist!(p.id, fields) }
        rescue ShopifyGateway::Error => e
          raise if @saved.empty?

          error = "Dados comuns salvos. #{e.message}"
        end
      end
      { saved: @saved, error: error }
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.error("ProductCatalog: #{e.class} ao gravar produtos #{ids.inspect}")
      raise Invalid, 'Falha ao gravar no Honey. Confira a Shopify antes de tentar novamente.'
    end

    private

    def positive_id(value)
      unless value.to_s.match?(/\A[1-9]\d{0,18}\z/) && value.to_i <= 2**63 - 1
        raise Invalid, 'Vínculo ausente ou inválido. Confira o produto e a variante.'
      end

      value.to_i
    end

    def check_revision!(product, revision)
      return if product && ProductCatalog.revision(product) == revision

      raise Invalid, 'Os dados no Honey mudaram. Recarregue a página antes de editar.'
    end

    def normalize(product, fields)
      unless fields.is_a?(Hash) && fields.any? && (fields.keys - EDITABLE).empty?
        raise Invalid, 'Campos de edição inválidos.'
      end

      fields.to_h do |key, value|
        raise Invalid, "#{LABELS[key]} inválido." unless value.is_a?(String) && value.size <= 255

        text = value.strip
        if text.empty? && !%w[compare_at_price tags cest vendor].include?(key)
          raise Invalid, "Preencha #{LABELS[key]}."
        end
        if MONEY.include?(key) && text.present?
          text = text.tr(',', '.')
          raise Invalid, "#{LABELS[key]} inválido. Use 123,45." unless text.match?(/\A\d{1,10}(\.\d{1,2})?\z/)
        end
        if OPTIONS.include?(key) && product[key].blank?
          raise Invalid, 'Não é possível criar uma nova opção na grade.'
        end
        if key == 'commercial_unit'
          text = text.upcase
          raise Invalid, 'A unidade deve ter até 6 caracteres.' if text.size > 6
        end
        raise Invalid, 'Origem inválida.' if key == 'origin' && !text.match?(/\A[0-8]\z/)
        [key, text.presence]
      end
    end

    def subset(edits, keys)
      edits.transform_values { |fields| fields.slice(*keys) }.reject { |_, fields| fields.empty? }
    end

    def shared_attributes(edits)
      subset(edits, SHARED).values.each_with_object({}) do |fields, result|
        result.merge!(fields) do |key, a, b|
          raise Invalid, "Use o mesmo valor de #{LABELS[key]} para todas as variantes." if a != b

          a
        end
      end
    end

    def validate_batch!(edits, shared, siblings)
      skus = []
      @locked.each do |id, product|
        attrs = edits.fetch(product, {})
        attrs = attrs.merge(shared) if siblings.include?(id)
        if (sku = attrs['sku'])
          if skus.include?(sku.downcase) || Product.where.not(id: id).where('TRIM(sku) = ?', sku).exists?
            raise Invalid, "O SKU #{sku} já está em uso."
          end
          skus << sku.downcase
        end
        candidate = product.dup
        candidate.assign_attributes(attrs)
        raise Invalid, "#{product.sku} · #{candidate.errors.full_messages.to_sentence}" unless candidate.valid?
      end
    end

    def persist!(id, fields)
      product = @locked.fetch(id)
      before = product.attributes
      product.update!(fields)
      fields.each_key do |key|
        next if before[key] == product[key]

        ProductUpdate.create!(product: product, user: @user, kinds: :success, field: key,
                              original_value: before[key], modified_value: product[key])
      end
      entry = @saved[id] ||= { values: {} }
      entry[:values].merge!(product.attributes.slice(*fields.keys))
      entry[:revision] = ProductCatalog.revision(product)
    end
  end
end
