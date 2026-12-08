module Ai
  # A IA que destrava pedidos que não integram. Junta os três corretores:
  #
  #   NCM       Ai::NcmFixer        produto sem NCM trava a NF-e (atacado, site, transferências, colocação)
  #   Endereço  Ai::AddressFixer    Correios recusa o pedido do site porque o CEP não existe
  #   Nota      Ai::FiscalNoteDoctor NF-e de produção rejeitada pela SEFAZ
  #
  # Os corretores também rodam sozinhos onde o erro aparece: o de NCM dentro dos geradores de nota, o de
  # endereço no fim da rodada da criação no Correios (FixAddressDataJob) e o de nota quando a SEFAZ rejeita
  # (AiFiscalNoteDoctorJob). Esta varredura pega o que ficou para trás e é o botão "Rodar agora" da tela.
  # Liga/desliga e regras: tela ADM › Agentes. Desligar tudo à força: AI_DOCTOR=off no Heroku.
  module Doctor
    LOOKBACK = 3.days
    MISSING_NCM = /NCM do SKU ([^,.\s]+)/

    module_function

    def sweep!
      return unless AiAgentSetting.current.enabled

      fix_missing_ncm! if AiAgentSetting.on?(:ncm)
      AddressFixer.run_pending
      CustomerContact.sweep!
      rejected_notes.each { |note| FiscalNoteDoctor.call(note) } if AiAgentSetting.on?(:nota_fiscal)
      QueueDoctor.run_pending
    end

    # SKUs citados em erros recentes de nota; depois de corrigir, os pedidos de atacado do Honey tentam de novo na hora.
    def fix_missing_ncm!
      texts = Attempt.where('created_at > ?', LOOKBACK.ago).where(status: :error).where('error LIKE ?', '%NCM do SKU%').pluck(:error)
      texts += FiscalNote.where('updated_at > ?', LOOKBACK.ago).where('error_message LIKE ?', '%NCM do SKU%').pluck(:error_message)
      skus = texts.flat_map { |t| t.to_s.scan(MISSING_NCM).flatten }.uniq
      return if skus.empty? || NcmFixer.call(skus).empty?

      B2bOrder.waiting_xml.each do |order|
        last = Attempt.where(b2b_order_id: order.id, kinds: :send_xml_honey).order(:id).last
        HoneyB2bLog.send_xml(order) if last&.error.to_s.include?('NCM do SKU')
      rescue StandardError => e
        Rails.logger.warn("[Ai::Doctor] pedido #{order.id}: #{e.message}")
      end
    end

    # Notas de produção rejeitadas que a IA ainda não analisou.
    def rejected_notes
      notes = FiscalNote.rejeitada.producao.where('updated_at > ?', LOOKBACK.ago).to_a
      seen = AiFix.where(kind: 'nota_fiscal', record_type: 'FiscalNote', record_id: notes.map(&:id)).pluck(:record_id).to_set
      notes.reject { |n| seen.include?(n.id) }
    end
  end
end
