module StockEntryPreviewsHelper
  def preview_variant(product)
    [product.shopify_product_name, product.option1, product.option2, product.option3].compact_blank.join(' · ')
  end

  def preview_quantity(value)
    number_with_precision(value, precision: 4, strip_insignificant_zeros: true, separator: ',', delimiter: '.')
  end

  def preview_price(value)
    return '—' if value.blank?

    amount = BigDecimal(value.to_s.tr(',', '.'), exception: false)
    return 'Revisar cadastro' unless amount&.finite?

    number_to_currency(amount, precision: amount.round(2) == amount ? 2 : 6, unit: 'R$', format: '%u %n', separator: ',', delimiter: '.')
  end
end
