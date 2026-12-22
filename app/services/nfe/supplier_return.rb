module Nfe
  # Devolução a fornecedor a partir da nota de entrada guardada no Honey (Logística › Notas Fiscais de Entrada).
  # Do XML dela saem o destinatário (quem emitiu), os produtos com o código do fornecedor, os valores e a alíquota
  # do ICMS: a devolução repete a tributação da entrada. Também conta o que já foi devolvido por outras notas avulsas.
  class SupplierReturn
    class Error < StandardError; end

    NS = StockEntries::XmlImport::NS
    # Notas que contam como devolvidas: as que valem ou ainda podem valer.
    COUNTED_STATUSES = (FiscalNote::ACTIVE_STATUSES + %w[erro]).freeze

    # Chave de NF-e: 44 dígitos, modelo 55 e dígito verificador certo.
    def self.valid_key?(value)
      key = Cnpj.digits(value)
      key.length == 44 && key[20, 2] == '55' && XmlBuilder.access_key_check_digit(key[0, 43]) == key[43].to_i
    end

    # nil quando a nota não está no Honey (a devolução segue com os dados digitados).
    def self.find(key)
      entry = StockEntry.find_by(access_key: Cnpj.digits(key))
      entry && new(entry)
    end

    # A nota de entrada como aparece nas observações da devolução. Só com a chave, número e série saem dela.
    def self.reference_text(key, entry = nil)
      date = entry&.issued_at&.in_time_zone&.strftime('%d/%m/%Y')
      "Devolução referente à NF-e nº #{key[25, 9].to_i}, série #{key[22, 3].to_i}#{", de #{date}" if date}, chave #{key}"
    end

    attr_reader :entry

    def initialize(entry)
      @entry = entry
    end

    def recipient
      address = inf.at_xpath('n:emit/n:enderEmit', NS) or raise Error, 'O XML da nota de entrada não tem o endereço do fornecedor.'
      emit = inf.at_xpath('n:emit', NS)
      registration = text(emit, 'n:IE')
      registration = '' unless registration.match?(/\d/)
      { name: text(emit, 'n:xNome'), document: text(emit, 'n:CNPJ').presence || text(emit, 'n:CPF'),
        ie_indicator: registration.present? ? 1 : 9, state_registration: registration.presence,
        street: text(address, 'n:xLgr'), number: text(address, 'n:nro').presence || 'S/N', complement: text(address, 'n:xCpl').presence,
        neighbourhood: text(address, 'n:xBairro'), city: text(address, 'n:xMun'), city_ibge_code: text(address, 'n:cMun'),
        state: text(address, 'n:UF'), zip: text(address, 'n:CEP') }
    end

    # Itens da nota de entrada, com o que ainda dá para devolver (:available).
    def lines(environment: 'producao', except: nil)
      returned = returned_quantities(environment, except)
      source_lines.map { |line| line.merge(available: [line[:quantity] - returned[line[:position]], BigDecimal('0')].max) }
    end

    # Impostos que a devolução ainda não sabe repetir: melhor não gerar do que gerar com valor errado.
    def unsupported_tax
      totals = inf.at_xpath('n:total/n:ICMSTot', NS)
      return 'IPI' if decimal(totals, 'n:vIPI').positive?
      return 'ICMS por substituição tributária' if decimal(totals, 'n:vST').positive?
      return 'outras despesas ou seguro' if (decimal(totals, 'n:vOutro') + decimal(totals, 'n:vSeg')).positive?
      return 'base de ICMS reduzida' if inf.xpath('n:det/n:imposto/n:ICMS/*/n:pRedBC', NS).any? { |node| node.text.to_d.positive? }

      nil
    end

    # Itens da nota avulsa: quantities é { posição => quantidade }. Desconto e frete da entrada vão proporcionais.
    def items(quantities, cfop:, taxed:, environment:, except: nil)
      raise Error, "A nota de entrada tem #{unsupported_tax}, que o Honey ainda não repete na devolução. Fale com o contador antes de emitir." if unsupported_tax

      by_position = lines(environment:, except:).index_by { |line| line[:position] }
      quantities.filter_map do |position, quantity|
        next unless quantity.positive?

        line = by_position[position] or raise Error, "O item #{position} não existe na nota de entrada."
        if quantity > line[:available]
          raise Error, "#{line[:code]}: dá para devolver até #{plain(line[:available])} (a nota tem #{plain(line[:quantity])})."
        end
        if taxed != line[:icms_rate].positive?
          raise Error, "#{line[:code]}: a nota de entrada #{line[:icms_rate].positive? ? 'tem' : 'não tem'} ICMS destacado e a natureza escolhida " \
                       "#{taxed ? 'tem' : 'não tem'}. Use uma natureza de devolução com a mesma tributação."
        end
        share = quantity / line[:quantity]
        line.slice(:position, :code, :description, :ncm, :cest, :origin, :unit, :unit_price)
            .merge(quantity: quantity, cfop: cfop, discount: (line[:discount] * share).round(2), freight: (line[:freight] * share).round(2),
                   icms_rate: (line[:icms_rate] if taxed)).compact
      end
    end

    private

    def inf
      @inf ||= begin
        doc = StockEntries::InvoiceXml.new(@entry).document
        doc&.at_xpath('//n:infNFe', NS) or raise Error, 'O XML desta nota de entrada não está guardado no Honey.'
      end
    end

    def source_lines
      @source_lines ||= inf.xpath('n:det', NS).map.with_index(1) do |det, position|
        prod = det.at_xpath('n:prod', NS)
        icms = det.at_xpath('n:imposto/n:ICMS/*', NS)
        { position: position, code: text(prod, 'n:cProd'), description: text(prod, 'n:xProd'), ncm: text(prod, 'n:NCM'),
          cest: text(prod, 'n:CEST').presence, origin: icms ? text(icms, 'n:orig').to_i : 0, unit: text(prod, 'n:uCom').presence || 'UN',
          quantity: decimal(prod, 'n:qCom'), unit_price: decimal(prod, 'n:vUnCom').round(4), discount: decimal(prod, 'n:vDesc'),
          freight: decimal(prod, 'n:vFrete'), icms_rate: icms ? decimal(icms, 'n:pICMS') : BigDecimal('0') }
      end
    end

    def returned_quantities(environment, except)
      notes = FiscalNote.where(standalone: true, reference_key: @entry.access_key, environment: environment, status: COUNTED_STATUSES)
      notes = notes.where.not(id: except.id) if except
      notes.pluck(:standalone_data).each_with_object(Hash.new(BigDecimal('0'))) do |data, sum|
        Array(data.to_h['items']).each { |item| sum[item['position'].to_i] += item['quantity'].to_d if item['position'].present? }
      end
    end

    def text(node, path) = node.at_xpath(path, NS)&.text.to_s.strip

    def decimal(node, path) = BigDecimal(node ? text(node, path).presence || '0' : '0')

    def plain(value) = value.frac.zero? ? value.to_i.to_s : value.to_s('F')
  end
end
