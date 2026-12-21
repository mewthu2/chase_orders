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
