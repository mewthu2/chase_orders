module ProductCatalogHelper
  def catalog_path(**overrides)
    product_catalog_path({ q: @list.query.presence, issue: @list.filter }.merge(overrides).compact)
  end

  def catalog_field(product, key, label)
    value = product[key].to_s
    value = product[key].strftime('%d/%m/%Y %H:%M') if %w[created_at updated_at].include?(key)
    value = value.tr('.', ',') if ProductCatalog::MONEY.include?(key)
    editable = @editable && ProductCatalog::EDITABLE.include?(key)
    editable = false if ProductCatalog::OPTIONS.include?(key) && value.blank?
    unless editable
      return tag.span(value.presence || '—', class: 'pc-value', title: value)
    end

    options = { class: 'pc-input', data: { field: key, original: value, shared: ProductCatalog::SHARED.include?(key) },
                aria: { label: "#{label} · #{product.sku.presence || product.id}" }, autocomplete: 'off' }
    if key == 'origin'
      return tag.select(options) { options_for_select((0..8).to_a, value) }
    end

    options[:inputmode] = 'decimal' if ProductCatalog::MONEY.include?(key)
    tag.input(**options, value: value, type: 'text', placeholder: '—', maxlength: 255, title: value)
  end
end
