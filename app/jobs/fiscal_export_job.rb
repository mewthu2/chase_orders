# Monta o download em lote das notas (FiscalExport): um ZIP por mês, na fila própria. Se o worker reiniciar no
# meio, os meses prontos ficam e ele continua do seguinte.
class FiscalExportJob < ApplicationJob
  queue_as :fiscal_export

  def perform(export_id)
    FiscalExport.expired.find_each(&:destroy)
    export = FiscalExport.find_by(id: export_id)
    return unless export&.running?

    scope = Finance::AllNotes.filtered(export.filters).where(status: Finance::AllNotes::ZIP_STATUSES)
    export.update!(status: 'gerando', total: scope.count)
    done = missing = 0
    ready = export.files.includes(:blob).to_h { |f| [f.filename.to_s, f.blob.metadata] }

    months(scope).each do |label, range|
      notes = scope.where(issued_at: range)
      count = notes.count
      next if count.zero?

      name = "notas-fiscais-#{label}.zip"
      if ready[name]
        missing += ready[name]['missing'].to_i
      else
        missing += build(export, name, notes, label) { |n| export.update_columns(done: done + n, updated_at: Time.current) }
      end
      done += count
      export.update!(done: done, missing: missing)
    end
    export.update!(status: 'pronto', finished_at: Time.current)
  rescue StandardError => e
    export&.update(status: 'erro', finished_at: Time.current, error: "#{e.class}: #{e.message}".truncate(500))
    AiFix.log!(kind: 'fila', status: 'falhou', subject: 'Download em lote das notas fiscais',
               summary: "O download \"#{export&.title}\" parou no meio. Peça de novo em Todas as Notas Fiscais.", reasoning: "#{e.class}: #{e.message}")
  end

  private

  def months(scope)
    first, last = scope.reorder(nil).pick(Arel.sql('MIN(fiscal_notes.issued_at)'), Arel.sql('MAX(fiscal_notes.issued_at)'))
    return [] unless first

    month = first.in_time_zone.to_date.beginning_of_month
    out = []
    while month <= last.in_time_zone.to_date
      out << [month.strftime('%Y-%m'), month.in_time_zone.all_month]
      month = month.next_month
    end
    out
  end

  def build(export, name, notes, label)
    Tempfile.create(['notas', '.zip'], binmode: true) do |file|
      added = 0
      missing = Finance::NotesArchive.write(file.path, notes, label: label, danfe: export.danfe) { |n| yield(added += n) }
      File.open(file.path, 'rb') do |io|
        blob = ActiveStorage::Blob.create_and_upload!(io: io, filename: name, content_type: 'application/zip', metadata: { missing: missing })
        export.files.attach(blob)
      end
      missing
    end
  end
end
