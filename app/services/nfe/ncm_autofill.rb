module Nfe
  # Nos geradores de NF-e: se algum item ficou sem NCM, a IA (Ai::NcmFixer) completa o produto e os itens
  # são montados de novo, em vez de a nota parar em "Dados fiscais ausentes: NCM do SKU ...".
  #
  #   items = build_items_with_ncm_autofill { build_items(recipient) }
  module NcmAutofill
    MISSING_NCM = /\ANCM do SKU (.+)\z/

    private

    def build_items_with_ncm_autofill
      before = missing.dup
      items = yield
      skus = missing.filter_map { |text| text[MISSING_NCM, 1] }.uniq
      return items if skus.empty? || Ai::NcmFixer.call(skus).empty?

      @missing = before
      yield
    end
  end
end
