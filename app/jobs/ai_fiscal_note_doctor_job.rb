# A SEFAZ rejeitou uma NF-e de produção: a IA diagnostica e corrige o que for seguro (Ai::FiscalNoteDoctor).
class AiFiscalNoteDoctorJob < ActiveJob::Base
  queue_as :correios_b2b

  def perform(fiscal_note_id)
    note = FiscalNote.find_by(id: fiscal_note_id)
    return unless note&.rejeitada?
    return if AiFix.exists?(kind: 'nota_fiscal', record_type: 'FiscalNote', record_id: note.id)

    Ai::FiscalNoteDoctor.call(note)
  end
end
