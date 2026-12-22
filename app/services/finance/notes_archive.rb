require 'zip'

module Finance
  # ZIP de um mês de notas num arquivo temporário: pasta por empresa com o XML (e o DANFE), a planilha do mês e,
  # se faltar algum arquivo, a lista do que faltou. As notas entram aos poucos: a memória não cresce com o mês.
  class NotesArchive
    SLICE = 40
    THREADS = 8
    COLS = [
      { k: :num, label: 'Número', t: :num }, { k: :serie, label: 'Série', t: :num }, { k: :tipo, label: 'Tipo', t: :status, map: AllNotes::KINDS },
      { k: :st, label: 'Situação', t: :status, map: FiscalNote::STATUS_LABELS.transform_values { |l| [l] } }, { k: :empresa, label: 'Empresa' },
      { k: :pedido, label: 'Pedido' }, { k: :party, label: 'Cliente ou fornecedor' }, { k: :valor, label: 'Valor da nota', t: :money },
      { k: :emissao, label: 'Emitida em', t: :dt }, { k: :natureza, label: 'Natureza da operação' }, { k: :cfop, label: 'CFOP' },
      { k: :chave, label: 'Chave de acesso' }, { k: :protocolo, label: 'Protocolo' }, { k: :origem, label: 'Origem', t: :status, map: AllNotes::SOURCES },
      { k: :arquivo, label: 'XML no ZIP', t: :bool }
    ].freeze

    # Devolve quantas notas ficaram sem arquivo. O bloco recebe quantas notas entraram a cada passo.
    def self.write(path, scope, label:, danfe: false, &progress) = new(path, scope, label, danfe).write(&progress)

    def initialize(path, scope, label, danfe)
      @path = path
      @scope = scope
      @label = label
      @danfe = danfe
      @companies = Company.all.index_by(&:id)
      @missing = []
      @rows = []
    end

    def write
      Zip::OutputStream.open(@path) do |zip|
        @scope.to_a.each_slice(SLICE) do |notes|
          docs = AllNotes.documents(notes)
          contents = download(notes.filter_map { |n| docs[n.uid] })
          notes.each { |note| add(zip, note, docs[note.uid], contents[note.uid]) }
          yield notes.size if block_given?
        end
        entry(zip, "notas-#{@label}.xlsx", HoneyTableXlsx.call(HoneyTable.new({}, rows: [], cols: COLS), @rows, sheet_name: 'Notas fiscais'))
        entry(zip, 'FALTARAM.txt', "Notas sem o arquivo neste ZIP:\n\n#{@missing.join("\n")}\n") if @missing.any?
      end
      @missing.size
    end

    private

    def add(zip, note, doc, files)
      xml, cancel = files
      @rows << row(note, xml.present?)
      return @missing << "#{describe(note)}: sem XML guardado" if xml.blank?

      folder = folder_for(note)
      base = note.access_key.presence ? "NFe#{note.access_key}" : "NFe-#{note.number}-serie#{note.series}-#{note.uid}"
      entry(zip, "#{folder}/XML/#{base}.xml", xml)
      entry(zip, "#{folder}/XML/#{base}-cancelamento.xml", cancel) if cancel.present?
      return unless @danfe

      begin
        entry(zip, "#{folder}/DANFE/#{base}.pdf", Nfe::Danfe.new(xml, cancelled: doc.cancelled?).render)
      rescue StandardError => e
        @missing << "#{describe(note)}: DANFE não gerado (#{e.class})"
      end
    end

    def entry(zip, name, content)
      zip.put_next_entry(name)
      zip.write(content)
    end

    def describe(note) = "Nota #{note.number}, série #{note.series}, chave #{note.access_key.presence || 'sem chave'}"

    def folder_for(note)
      company = @companies[note.company_id]
      name = company ? "#{company.trade_name.presence || company.legal_name} #{company.cnpj.to_s.gsub(/\D/, '')}" : 'Sem empresa'
      I18n.transliterate(name).gsub(/[^\w\- ]/, '').squish
    end

    def row(note, file)
      { num: note.number, serie: note.series, tipo: note.doc_kind, st: note.status, empresa: @companies[note.company_id]&.selection_label,
        pedido: note.b2b_order_id ? "##{note.b2b_order_id}" : note.order_ref, party: note.party, valor: note.total_value, emissao: note.issued_at,
        natureza: note.operation_nature, cfop: note.cfop_summary, chave: note.access_key, protocolo: note.protocol, origem: note.source, arquivo: file }
    end

    # { uid => [xml, cancelamento] }. As threads só baixam do storage; o banco fica na thread do job.
    def download(docs)
      queue = Queue.new
      docs.select(&:xml_available?).each { |d| queue << [d.uid, d.xml.blob, (d.cancel_xml.blob if d.cancel_xml&.attached?)] }
      out = {}
      lock = Mutex.new
      Array.new([THREADS, queue.size].min) do
        Thread.new do
          Rails.application.executor.wrap do
            while (item = (queue.pop(true) rescue nil))
              uid, xml, cancel = item
              files = [read(xml), cancel && read(cancel)]
              lock.synchronize { out[uid] = files }
            end
          end
        end
      end.each(&:join)
      out
    end

    # Arquivo que sumiu do storage entra na lista do que faltou; outro erro derruba o lote (e avisa).
    def read(blob)
      blob.download
    rescue ActiveStorage::FileNotFoundError
      nil
    end
  end
end
