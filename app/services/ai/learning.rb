module Ai
  # Como o agente aprende: cada avaliação da equipe numa correção vira uma regra "aprendida" (AiRule), que
  # entra no prompt dos próximos casos da mesma área. "Errado" com o valor certo também corrige o dado agora.
  # Quando alguém troca à mão um NCM que a IA gravou (Dados fiscais dos produtos), isso conta como "Errado".
  module Learning
    module_function

    # verdict: 'certo' ou 'errado'. correct_value: NCM ou CEP certo (opcional, só em "errado").
    def feedback!(fix, verdict:, user: nil, note: nil, correct_value: nil)
      verdict = verdict.to_s
      raise ArgumentError, 'avaliação inválida' unless %w[certo errado].include?(verdict)

      note = note.to_s.strip
      value = correct_value.to_s.strip
      AiFix.transaction do
        fix.update!(feedback: verdict, feedback_note: note.presence, feedback_user_id: user&.id, feedback_at: Time.current)
        fixed_text = verdict == 'errado' && value.present? ? correct_now!(fix, value) : nil
        learn!(fix, verdict, note, value, fixed_text, user)
        fixed_text
      end
    end

    # Alguém editou o NCM do produto: se foi a IA que tinha gravado, aprende com a troca.
    def ncm_changed_by_hand!(product, before:, user: nil)
      return if before.blank? || before == product.ncm || product.ncm.blank?

      model = NcmFixer.model_of(product.sku)
      fix = AiFix.where(kind: 'ncm', status: 'aplicada', subject: model, feedback: nil).order(:id).last
      return unless fix && Array(fix.field_changes).any? { |c| c['depois'] == before }

      feedback!(fix, verdict: 'errado', user: user, correct_value: product.ncm,
                note: "#{user&.name || 'Alguém'} trocou à mão o NCM de #{product.sku} de #{before} para #{product.ncm} em Dados fiscais dos produtos.")
    end

    def correct_now!(fix, value)
      case fix.kind
      when 'ncm'
        ncm = value.gsub(/\D/, '')
        raise ArgumentError, 'o NCM certo precisa ter 8 dígitos' unless ncm.match?(/\A\d{8}\z/)

        ai_values = Array(fix.field_changes).map { |c| c['depois'] }.compact.uniq
        skus = Array(fix.field_changes).map { |c| c['sku'] }.compact
        count = Product.where(sku: skus, ncm: ai_values).update_all(ncm: ncm, updated_at: Time.current)
        "NCM #{ncm} gravado em #{count} SKU(s) do modelo #{fix.subject}."
      when 'endereco'
        cep = value.gsub(/\D/, '')
        raise ArgumentError, 'o CEP certo precisa ter 8 dígitos' unless cep.size == 8

        correction = fix.record.is_a?(AddressCorrection) ? fix.record : nil
        return nil unless correction

        correction.update!(cep: cep)
        "CEP #{cep} gravado na correção do pedido #{correction.tiny_order_id}."
      end
    end

    def learn!(fix, verdict, note, value, fixed_text, user)
      return if verdict == 'certo' && note.blank? && fix.kind != 'ncm'

      label = AiFix::KINDS.dig(fix.kind, 0) || fix.kind
      body = []
      body << "Caso: #{fix.subject}.#{" #{context_for(fix)}" if context_for(fix).present?}"
      body << "O que a IA fez: #{fix.summary}"
      body << "Motivo que a IA deu: #{fix.reasoning}" if fix.reasoning.present?
      if verdict == 'certo'
        body << 'A equipe CONFIRMOU que está certo. Use como exemplo para casos parecidos.'
      else
        body << 'A equipe disse que está ERRADO.'
        body << "O certo é: #{value}." if value.present?
      end
      body << "Explicação da equipe: #{note}" if note.present?
      AiRule.create!(title: "#{label}: #{fix.subject} (#{verdict})", body: body.join("\n"), areas: fix.kind, source: 'aprendido',
                     ai_fix: fix, user: user, position: 1_000)
    end

    def context_for(fix)
      return nil unless fix.kind == 'ncm' && fix.record.is_a?(Product)

      "Produto: #{fix.record.shopify_product_name}#{" (tags: #{fix.record.tags})" if fix.record.tags.present?}."
    end
  end
end
