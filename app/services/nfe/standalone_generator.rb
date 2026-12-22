module Nfe
  # Gera e assina uma NF-e avulsa: sem pedido de origem, com a empresa emissora, o destino, a natureza e os produtos
  # escolhidos na tela Notas Fiscais avulsas. Sai como rascunho; só vai à SEFAZ pelo botão Emitir na SEFAZ.
  # Natureza com finalidade Devolução exige a chave da nota de entrada. Com a nota no Honey, fornecedor, valores e
  # impostos vêm do XML dela (Nfe::SupplierReturn) e só as quantidades são escolhidas.
  # replaces: nota avulsa que está sendo corrigida. Se ela nunca valeu na SEFAZ, o número é reaproveitado.
  class StandaloneGenerator
    class Error < StandardError; end
    include NcmAutofill

    RECIPIENT_FIELDS = %i[name document ie_indicator state_registration street number complement neighbourhood city
                          state zip city_ibge_code phone email].freeze
    ITEM_FIELDS = %i[position sku description ncm unit quantity unit_price].freeze
    FREIGHT_MODES = { '9' => 'Sem frete', '0' => 'Por conta de quem emite', '1' => 'Por conta do destinatário', '2' => 'Por conta de terceiros' }.freeze
    PAYMENTS = %w[90 17 15 03 04 01].freeze
    MAX_ITEMS = 990
    RETURN_PURPOSE = 4

    # Naturezas que esta tela emite: saída normal ou devolução. Entrada, exportação, complementar e ajuste têm outro XML.
    def self.natures_for(company)
      company.available_natures.active.ordered.select { |n| [1, RETURN_PURPOSE].include?(n.purpose) && %w[? 5 6].include?(n.cfop[0]) }
    end

    def self.call(**args) = new(**args).call

    def initialize(company:, nature:, form:, replaces: nil, user: nil)
      @company = company
      @nature = nature
      @form = form.to_h.deep_symbolize_keys
      @replaces = replaces
      @user = user
      @environment = company&.environment.to_s
    end

    def call
      ensure_can_issue!
      ensure_replaceable!
      recipient = build_recipient
      items = build_items_with_ncm_autofill { build_items(recipient) }
      raise Error, "Falta preencher: #{missing.uniq.to_sentence}." if missing.any?
      raise Error, 'Coloque pelo menos um produto com quantidade.' if items.empty?
      raise Error, "A NF-e aceita até #{MAX_ITEMS} produtos." if items.size > MAX_ITEMS

      ActiveRecord::Base.transaction do
        @company.with_lock do
          @replaces&.lock!
          ensure_replaceable!
          # O saldo a devolver é conferido de novo dentro da trava: duas devoluções ao mesmo tempo passariam do total.
          items = build_items(recipient) if source
          create_note(recipient, items)
        end
      end
    rescue SupplierReturn::Error, XmlBuilder::Error, Signer::Error, Certificate::Error,
           ActiveRecord::RecordInvalid, ActiveRecord::RecordNotDestroyed => e
      raise Error, e.message
    end

    private

    def missing = (@missing ||= [])

    def return? = @nature.purpose == RETURN_PURPOSE

    def reference_key = (Cnpj.digits(@form[:reference_key]) if return?)

    # A nota de entrada no Honey, quando a chave é de uma delas.
    def source
      return @source if defined?(@source)

      @source = return? ? SupplierReturn.find(reference_key) : nil
    end

    def ensure_can_issue!
      raise Error, 'Escolha a empresa que vai emitir a nota.' unless @company
      raise Error, 'Escolha a natureza de operação.' unless @nature
      raise Error, "A empresa #{@company.legal_name} não está ativa ou não tem certificado digital válido." unless @company.ready_to_issue?
      raise Error, 'Esta natureza de operação não serve para nota avulsa desta empresa.' unless self.class.natures_for(@company).include?(@nature)
      ensure_reference! if return?
    end

    def ensure_reference!
      raise Error, 'Devolução: coloque a chave de acesso da nota de entrada (44 números).' if reference_key.blank?
      raise Error, 'A chave de acesso da nota de entrada não é válida. Confira os 44 números.' unless SupplierReturn.valid_key?(reference_key)
      return unless source && source.entry.company_id != @company.id

      raise Error, "A nota de entrada nº #{source.entry.number} é da empresa #{source.entry.company&.selection_label || 'de outro CNPJ'}. " \
                   'A devolução precisa sair por ela.'
    end

    def ensure_replaceable!
      return unless @replaces
      raise Error, 'Só dá para corrigir por aqui uma nota avulsa.' unless @replaces.standalone?
      raise Error, 'Esta nota já foi autorizada: cancele na SEFAZ antes de gerar outra no lugar.' if @replaces.autorizada?
      raise Error, 'Esta nota ficou sem resposta da SEFAZ. Consulte-a antes de gerar outra no lugar.' if @replaces.erro?
    end

    def build_recipient
      if source then source.recipient
      elsif @form[:recipient_mode] == 'empresa' then company_recipient
      else typed_recipient
      end.tap { |recipient| check_recipient(recipient) }
    end

    def company_recipient
      c = Company.active.find_by(id: @form[:recipient_company_id]) or raise Error, 'Escolha a empresa de destino.'
      { name: c.legal_name, document: Cnpj.digits(c.cnpj), ie_indicator: c.state_registration.present? ? 1 : 9,
        state_registration: c.state_registration, street: c.street, number: c.number.presence || 'S/N', complement: c.complement,
        neighbourhood: c.neighbourhood, city: c.city, city_ibge_code: c.city_ibge_code, state: c.state, zip: Cnpj.digits(c.zip),
        phone: c.phone, email: c.email }
    end

    def typed_recipient
      data = RECIPIENT_FIELDS.index_with { |field| @form.dig(:recipient, field).to_s.squish.presence }
      data[:document] = Cnpj.digits(data[:document])
      data[:zip] = Cnpj.digits(data[:zip])
      data[:state] = data[:state].to_s.upcase
      data[:number] ||= 'S/N'
      data[:ie_indicator] = [1, 2, 9].include?(data[:ie_indicator].to_i) ? data[:ie_indicator].to_i : 9
      data[:city_ibge_code] = Cnpj.digits(data[:city_ibge_code]).presence || Ibge.lookup(data[:zip]).to_h[:ibge]
      data
    end

    def check_recipient(recipient)
      raise Error, 'O destino é a própria empresa que emite a nota.' if recipient[:document] == Cnpj.digits(@company.cnpj)

      missing << 'nome do destinatário' if recipient[:name].blank?
      missing << 'CNPJ ou CPF válido do destinatário' unless Cnpj.valid_document?(recipient[:document])
      missing << 'endereço completo do destinatário' if recipient.values_at(:street, :neighbourhood, :city).any?(&:blank?) || recipient[:zip].to_s.length != 8
      missing << 'UF do destinatário' unless Company::STATES.key?(recipient[:state])
      missing << 'código IBGE da cidade do destinatário' unless recipient[:city_ibge_code].to_s.match?(/\A\d{7}\z/)
      missing << 'inscrição estadual do destinatário (contribuinte do ICMS)' if recipient[:ie_indicator] == 1 && recipient[:state_registration].blank?
      check_reference_issuer(recipient) if return?
    end

    # A nota de entrada foi emitida pelo fornecedor (ou pela própria empresa, na entrada de importação ou de produtor).
    def check_reference_issuer(recipient)
      issuer = reference_key[6, 14]
      return if [recipient[:document].to_s.rjust(14, '0'), Cnpj.digits(@company.cnpj)].include?(issuer)

      raise Error, "A chave é de uma nota do CNPJ #{Cnpj.format(issuer)}, diferente do destinatário. A devolução vai para quem emitiu a nota de entrada."
    end

    def cfop(recipient)
      @nature.cfop_for(company_state: @company.state, recipient_state: recipient[:state], non_contributor: recipient[:ie_indicator] == 9)
    end

    def build_items(recipient)
      return return_items(recipient) if source

      code = cfop(recipient)
      rows = form_items.select { |row| row.values_at(:sku, :description).any?(&:present?) }
      products = Product.where(sku: rows.map { |row| row[:sku].to_s.strip }.compact_blank).index_by { |p| p.sku.upcase }
      rows.each_with_index.map { |row, index| typed_item(row, index, products, code) }
    end

    def return_items(recipient)
      quantities = form_items.to_h { |row| [row[:position].to_i, decimal(row[:quantity])] }
      source.items(quantities, cfop: cfop(recipient), taxed: @nature.icms_taxed?, environment: @environment, except: @replaces)
    end

    def typed_item(row, index, products, cfop)
      sku = row[:sku].to_s.strip
      product = products[sku.upcase]
      label = sku.presence || "#{index + 1}º produto"
      ncm = Cnpj.digits(row[:ncm]).presence || Cnpj.digits(product&.ncm)
      quantity = decimal(row[:quantity])
      price = decimal(row[:unit_price]).round(4)
      missing << (sku.present? ? "NCM do SKU #{sku}" : "NCM do #{label}") unless ncm.length == 8
      missing << "quantidade de #{label}" unless quantity.positive?
      missing << "valor unitário de #{label}" unless price.positive?
      { code: sku.presence || format('AV%03d', index + 1), ncm: ncm, cest: product&.cest.presence, origin: product&.origin || 0,
        description: (row[:description].presence || product&.shopify_product_name.presence || sku).to_s.squish.first(120),
        unit: row[:unit].to_s.strip.presence&.first(6) || product&.commercial_unit.presence || 'UN',
        quantity: quantity, unit_price: price, cfop: cfop }
    end

    def form_items
      rows = @form[:items]
      rows = rows.values if rows.is_a?(Hash)
      Array(rows)
    end

    # "1.234,56", "1234,56" e "1234.56".
    def decimal(value)
      text = value.to_s.strip
      text = text.delete('.').tr(',', '.') if text.include?(',')
      BigDecimal(text.presence || '0')
    rescue ArgumentError
      BigDecimal('0')
    end

    def note_context(recipient)
      { company_state: @company.state, recipient_state: recipient[:state], customer: recipient[:name] }
    end

    def additional_info(recipient)
      [@nature.notes_for(**note_context(recipient)), (SupplierReturn.reference_text(reference_key, source&.entry) if return?),
       @form[:additional_info].to_s.squish.presence].compact.join(' | ').first(5000).presence
    end

    # Transferência e devolução nunca têm cobrança.
    def payment_method
      return '90' if return? || @nature.transfer?

      PAYMENTS.include?(@form[:payment_method].to_s) ? @form[:payment_method].to_s : '90'
    end

    def freight_mode = FREIGHT_MODES.key?(@form[:freight_mode].to_s) ? @form[:freight_mode].to_s : '9'

    def final_consumer?(recipient)
      return false if return? || @nature.transfer? || same_owner?(recipient)

      @nature.final_consumer?
    end

    def same_owner?(recipient) = recipient[:document].to_s.length == 14 && recipient[:document][0, 8] == Cnpj.digits(@company.cnpj)[0, 8]

    # Transferência e remessa vão com o IBS/CBS de não incidência, como nas outras telas; venda e devolução, pela natureza.
    def ibs_cbs_exempt = (XmlBuilder::IBS_CBS_TRANSFER if !return? && !@nature.sale?)

    # O registro (e o número) da nota corrigida, quando ela nunca valeu na SEFAZ e é da mesma numeração.
    def reusable_note
      return unless @replaces && @replaces.company_id == @company.id && @replaces.environment == @environment && @replaces.series == @company.nfe_series
      return @replaces if @replaces.rascunho? || @replaces.assinada?

      @replaces if @replaces.rejeitada? && Transmitter::NOT_REUSABLE_CODES.exclude?(@replaces.sefaz_status_code.to_s)
    end

    def create_note(recipient, items)
      reused = reusable_note
      number = reused&.number || @company.current_nfe_number(@environment)
      issued_at = Time.current
      amount = items.sum { |i| (i[:quantity] * i[:unit_price]).round(2) - i[:discount].to_d + i[:freight].to_d }
      result = XmlBuilder.new(
        company: @company, recipient: recipient, items: items, number: number, series: @company.nfe_series,
        operation_nature: @nature.description, issued_at: issued_at, purpose: @nature.purpose, final_consumer: final_consumer?(recipient),
        tax: @nature.tax_rules(company_state: @company.state, recipient_state: recipient[:state], issued_at: issued_at),
        additional_info: additional_info(recipient), fisco_info: @nature.fisco_notes_for(**note_context(recipient)),
        environment: @environment, freight_mode: freight_mode, references: [reference_key].compact,
        payments: (payment_method == '90' ? nil : [{ method: payment_method, amount: amount }]), ibs_cbs_exempt: ibs_cbs_exempt
      ).call
      signed_xml = Signer.new(@company.nfe_certificate).sign(result.xml)

      note = reused || FiscalNote.new(company: @company, number: number, series: @company.nfe_series)
      note.assign_attributes(
        standalone: true, recipient_name: recipient[:name].to_s.first(255), reference_key: reference_key, standalone_data: form_data(items),
        access_key: result.access_key, environment: @environment, payment_method: payment_method, operation_nature_id: @nature.id,
        operation_nature: @nature.description, cfop_summary: items.map { |i| i[:cfop] }.uniq.join(', '), status: :rascunho,
        total_value: result.total, issued_at: issued_at, protocol: nil, error_message: nil, sefaz_status_code: nil, sefaz_message: nil,
        sefaz_receipt: nil, authorized_at: nil
      )
      note.save!
      note.xml.attach(FiscalNote.uploaded_xml(signed_xml, "NFe#{result.access_key}.xml"))
      @company.advance_nfe_number!(number, @environment) unless reused
      # Trocou a empresa emissora de um rascunho: o antigo sai e devolve o número dele.
      @replaces.discard! if @replaces && !reused && (@replaces.rascunho? || @replaces.assinada?)
      note
    end

    # O que foi digitado, para "Corrigir" abrir a tela preenchida, e a conta do que já foi devolvido.
    def form_data(items)
      { recipient_mode: @form[:recipient_mode], recipient_company_id: @form[:recipient_company_id], recipient: @form[:recipient],
        freight_mode: freight_mode, payment_method: payment_method, additional_info: @form[:additional_info], created_by: @user&.name,
        items: items.map do |i|
          { position: i[:position], sku: i[:code], description: i[:description], ncm: i[:ncm], unit: i[:unit],
            quantity: i[:quantity].to_s('F'), unit_price: i[:unit_price].to_s('F') }.compact
        end }
    end
  end
end
