module StockEntries
  # O SKU da colocação é normalizado na importação. Para vincular, precisamos do cProd original,
  # inclusive nas entradas importadas antes de existir a vinculação.
  class InvoiceXml
    NS = XmlImport::NS
    attr_reader :blob_id

    def initialize(entry)
      @entry = entry
      @blob_id = entry.xml.blob&.id
    end

    def document
      return @document if defined?(@document)

      @document = Nokogiri::XML(@entry.xml.download) { |c| c.strict.nonet } if blob_id
    rescue Nokogiri::XML::SyntaxError, ActiveStorage::FileNotFoundError, ActiveStorage::IntegrityError
      @document = nil
    end

    def authorized_normal?
      return false unless document

      inf = document.at_xpath('/n:nfeProc/n:NFe/n:infNFe', NS)
      protocol = document.at_xpath('/n:nfeProc/n:protNFe/n:infProt', NS)
      date = inf&.at_xpath('n:ide/n:dhEmi', NS)&.text
      inf && protocol && inf['Id'] == "NFe#{@entry.access_key}" && date.present? && @entry.issued_at &&
        Time.zone.iso8601(date).to_i == @entry.issued_at.to_i &&
        inf.at_xpath('n:ide/n:tpAmb', NS)&.text == '1' && inf.at_xpath('n:ide/n:finNFe', NS)&.text == '1' &&
        protocol.at_xpath('n:chNFe', NS)&.text == @entry.access_key && protocol.at_xpath('n:nProt', NS)&.text.present? &&
        protocol.at_xpath('n:tpAmb', NS)&.text == '1' &&
        %w[100 150].include?(protocol.at_xpath('n:cStat', NS)&.text)
    rescue ArgumentError
      false
    end

    def codes_by_position
      inf = document&.at_xpath('/n:nfeProc/n:NFe/n:infNFe | /n:NFe/n:infNFe', NS)
      return {} unless inf && inf['Id'] == "NFe#{@entry.access_key}"

      # XmlImport usa a ordem dos elementos det, independentemente do atributo nItem.
      @codes_by_position ||= inf.xpath('n:det', NS).each_with_index.to_h do |det, index|
        [index + 1, det.at_xpath('n:prod/n:cProd', NS)&.text]
      end
    end
  end
end
