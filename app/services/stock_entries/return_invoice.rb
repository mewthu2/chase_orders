module StockEntries
  # No XML de compra, o emitente vira o destinatário. Não usamos endereço, preço
  # ou código do catálogo atual e não recalculamos o ICMS como uma nova venda.
  class ReturnInvoice
    Error = Nfe::SupplierReturnGenerator::Error
    NS = XmlImport::NS
    attr_reader :recipient, :states, :tax, :cfop

    def initialize(entry, balance, nature)
      @entry, @balance = entry, balance
      xml = InvoiceXml.new(entry)
      raise Error, 'Confira o XML de produção e o protocolo de autorização da entrada.' unless xml.authorized_normal?

      inf = xml.document.at_xpath('/n:nfeProc/n:NFe/n:infNFe', NS)
      validate_source!(inf)
      @details = inf.xpath('n:det', NS)
      @recipient = supplier(inf.at_xpath('n:emit', NS))
      @states = { company_state: entry.company.state, recipient_state: recipient[:state] }
      @cfop = nature.cfop_for(**states)
      @tax = nature.tax_rules(**states)
      unless cfop.match?(/\A[56]20[12]\z/)
        raise Error, 'Confira o CFOP da natureza. Este fluxo atende devolução de compra para industrialização ou comercialização.'
      end
    end

    def line(item, quantity)
      det = @details[item.position - 1]
      prod = det&.at_xpath('n:prod', NS)
      code = text(prod, 'n:cProd')
      price = text(prod, 'n:vUnCom').to_d
      unless code.present? && code.upcase == item.sku && text(prod, 'n:qCom').to_d == item.quantity &&
             price.positive? && price.round(6) == item.unit_price && text(prod, 'n:vProd').to_d == item.total &&
             (price * item.quantity).round(2) == item.total && text(prod, 'n:indTot') == '1' &&
             text(prod, 'n:uCom').present? && text(prod, 'n:uCom') == text(prod, 'n:uTrib') &&
             text(prod, 'n:qTrib').to_d == item.quantity
        raise Error, "Confira os valores e as unidades comercial e tributável da linha #{item.position} no XML."
      end
      # A faixa 5/6.15x também começa por 1, mas é transferência entre estabelecimentos.
      unless text(prod, 'n:CFOP').match?(/\A[56]1(?:0[1-9]|1\d|2[0-3])\z/)
        raise Error, "A linha #{item.position} não é uma venda comum do fornecedor. Consulte o fiscal."
      end

      amounts = { quantity: }
      { product_total: 'vProd', discount: 'vDesc', freight: 'vFrete', insurance: 'vSeg', other: 'vOutro' }.each do |field, tag|
        amounts[field] = @balance.share(item, field, text(prod, "n:#{tag}").to_d, quantity)
      end
      if !amounts[:product_total].positive? || (amounts[:product_total] - price * quantity).abs > 0.01.to_d ||
         amounts[:discount] > amounts[:product_total]
        raise Error, "Confira o arredondamento do valor da linha #{item.position} com o fiscal."
      end

      icms = original_icms(det, item, amounts)
      product = amounts.merge(code:, description: text(prod, 'n:xProd'), ncm: text(prod, 'n:NCM'),
                              ean: text(prod, 'n:cEAN'), ean_trib: text(prod, 'n:cEANTrib'),
                              cest: text(prod, 'n:CEST'), unit: text(prod, 'n:uCom'), origin: item.origin,
                              unit_price: price, cfop:, returned_icms: icms)
      [product, amounts]
    end

    private

    def text(node, path) = node&.at_xpath(path, NS)&.text.to_s.strip

    def validate_source!(inf)
      key = @entry.access_key
      unless text(inf, 'n:dest/n:CNPJ') == SupplierReturn::ISSUER_CNPJ &&
             text(inf, 'n:emit/n:CNPJ') == @entry.supplier_cnpj && key[6, 14] == @entry.supplier_cnpj &&
             @entry.supplier_cnpj.first(8) != SupplierReturn::ISSUER_CNPJ.first(8) && Nfe::Cnpj.valid?(@entry.supplier_cnpj) &&
             text(inf, 'n:ide/n:tpNF') == '1' && text(inf, 'n:ide/n:mod') == '55' && key[20, 2] == '55' &&
             key[22, 3].to_i == @entry.series && key[25, 9].to_i == @entry.number &&
             key.last.to_i == Nfe::XmlBuilder.access_key_check_digit(key.first(43))
        raise Error, 'Confira a chave, o fornecedor e o destinatário da NF-e de compra da 0002.'
      end
    end

    def supplier(emit)
      address = emit.at_xpath('n:enderEmit', NS)
      data = { name: text(emit, 'n:xNome'), document: @entry.supplier_cnpj, state_registration: text(emit, 'n:IE'),
               street: text(address, 'n:xLgr'), number: text(address, 'n:nro'), neighbourhood: text(address, 'n:xBairro'),
               city: text(address, 'n:xMun'), city_ibge_code: text(address, 'n:cMun'), state: text(address, 'n:UF'),
               zip: text(address, 'n:CEP') }
      if data.values.any?(&:blank?) || !data[:state_registration].match?(/\A\d{2,14}\z/) ||
         !data[:city_ibge_code].match?(/\A\d{7}\z/) || !data[:zip].match?(/\A\d{8}\z/) || !Company::STATES.key?(data[:state])
        raise Error, 'Confira o endereço e a inscrição estadual do fornecedor no XML de entrada.'
      end
      data.merge(ie_indicator: 1, complement: text(address, 'n:xCpl'))
    end

    def original_icms(det, item, amounts)
      group = det.at_xpath('n:imposto/n:ICMS/*', NS)
      situation = text(group, 'n:CST').presence || text(group, 'n:CSOSN')
      unless (Nfe::XmlBuilder::NORMAL_ICMS_CST + Nfe::XmlBuilder::SIMPLES_CSOSN).include?(situation) &&
             text(group, 'n:orig').match?(/\A[0-8]\z/) && det.xpath('n:imposto//n:vIPI | n:imposto//n:vICMSST |
             n:imposto//n:vFCP | n:imposto//n:vICMSDeson | n:imposto//n:vII | n:imposto//n:vIS', NS).none? { |v| v.text.to_d.nonzero? }
        raise Error, "Tributação especial na linha #{item.position}. Peça revisão fiscal antes de devolver."
      end
      if text(det, 'n:imposto/n:IBSCBS/n:gIBSCBS/n:vBC').to_d.positive? && tax.dig(:ibs_cbs, :mode) != 'taxed'
        raise Error, "Confira o destaque de IBS/CBS da linha #{item.position} e a configuração da natureza com o fiscal."
      end
      if (situation == '00') != (tax[:icms_situation] == '00')
        raise Error, "O destaque de ICMS da natureza diverge da entrada na linha #{item.position}. Consulte o fiscal."
      end
      return unless situation == '00'

      rate = text(group, 'n:pICMS').to_d
      base = text(group, 'n:vBC').to_d
      value = text(group, 'n:vICMS').to_d
      unless rate.positive? && base.positive? && ((base * rate / 100).round(2) - value).abs <= 0.01.to_d
        raise Error, "Confira o ICMS da linha #{item.position} na entrada."
      end
      amounts[:icms_base] = @balance.share(item, :icms_base, base, amounts[:quantity])
      amounts[:icms] = @balance.share(item, :icms, value, amounts[:quantity])
      { icms_rate: rate, icms_base: amounts[:icms_base], icms: amounts[:icms] }
    end
  end
end
