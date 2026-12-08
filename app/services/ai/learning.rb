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

    # Caso que o agente não resolveu ("Não corrigiu" ou "Falhou"): um admin sugere a correção. Ela é aplicada
    # agora, fica registrada como correção da equipe e vira regra aprendida para o agente fazer igual da próxima vez.
    # values: ncm (NCM do produto), cep/cidade/uf/bairro/numero/complemento (endereço, todos opcionais: sem
    # nenhum, fica só a orientação). Devolve o texto do que foi feito.
    def suggest!(fix, user:, note:, values: {})
      raise ArgumentError, 'só dá para sugerir correção num caso que o agente não resolveu' unless %w[sem_alteracao falhou].include?(fix.status)

      note = note.to_s.strip
      raise ArgumentError, 'explique a correção: é com isso que o agente aprende' if note.blank?

      values = values.to_h.transform_keys(&:to_s).transform_values { |v| v.to_s.strip }.compact_blank
      AiFix.transaction do
        done, changes, record = apply_suggestion!(fix, values)
        fix.update!(feedback: 'sugerido', feedback_note: note, feedback_user_id: user&.id, feedback_at: Time.current)
        AiFix.create!(kind: fix.kind, status: 'aplicada', subject: fix.subject, source: 'equipe', record: record || fix.record,
                      summary: "Correção sugerida por #{user&.name || 'alguém da equipe'}: #{done}", reasoning: note,
                      field_changes: changes)
        learn_suggestion!(fix, note, done, user)
        done
      end
    end

    def apply_suggestion!(fix, values)
      case fix.kind
      when 'ncm'
        ncm = values['ncm'].to_s.gsub(/\D/, '')
        raise ArgumentError, 'informe o NCM certo com 8 dígitos' unless ncm.match?(/\A\d{8}\z/)

        products = Product.where('sku = :s OR sku LIKE :like', s: fix.subject, like: "#{Product.sanitize_sql_like(fix.subject)}-%").where(ncm: [nil, '']).to_a
        raise ArgumentError, "nenhum SKU do modelo #{fix.subject} está sem NCM" if products.empty?

        Product.where(id: products.map(&:id)).update_all(ncm: ncm, updated_at: Time.current)
        ["NCM #{ncm} gravado em #{products.size} SKU(s) do modelo #{fix.subject}.",
         products.map { |p| { sku: p.sku, campo: 'ncm', antes: nil, depois: ncm } }, products.first]
      when 'endereco'
        suggest_address!(fix, values)
      when 'fila'
        suggest_queue!(fix, values)
      else
        ['Orientação registrada para o agente (nada foi alterado na nota).', [], nil]
      end
    end

    def suggest_address!(fix, values)
      tiny_order_id = fix.subject[/\d{6,}/]
      raise ArgumentError, 'não achei o número do pedido neste caso' unless tiny_order_id

      fields = values.slice('cep', 'cidade', 'uf', 'bairro', 'numero', 'complemento')
      # Nenhum campo: a equipe só explica como resolver (ex.: já corrigiu no Tiny); o agente aprende com isso.
      return ['Orientação registrada para o agente (nada foi alterado no pedido).', [], nil] if fields.empty?

      if fields['cep']
        fields['cep'] = fields['cep'].gsub(/\D/, '')
        raise ArgumentError, 'o CEP precisa ter 8 dígitos' unless fields['cep'].size == 8

        found = Nfe::Ibge.lookup(fields['cep'])
        raise ArgumentError, "o CEP #{fields['cep']} não existe no ViaCEP" unless found

        fields['cidade'] ||= found[:city]
        fields['uf'] ||= found[:state]
        fields['bairro'] ||= found[:neighbourhood].presence
      end
      fields['uf'] = fields['uf'].upcase if fields['uf']
      fields.compact_blank!

      correction = AddressCorrection.find_or_initialize_by(tiny_order_id: tiny_order_id)
      changes = fields.map { |field, value| { campo: field, antes: correction[field].presence, depois: value } }
      correction.assign_attributes(fields)
      correction.save!
      ["Endereço do pedido #{tiny_order_id} corrigido (#{fields.map { |k, v| "#{k}: #{v}" }.join(', ')}). A próxima rodada já usa o endereço novo.",
       changes, correction]
    end

    # Fila: campos de endereço do pedido (opcionais). Sem nenhum, fica só a orientação para o agente.
    def suggest_queue!(fix, values)
      tiny_order_id = fix.subject[/pedido Tiny (\d+)/, 1]
      fields = values.slice('cep', 'bairro', 'numero', 'complemento').compact_blank
      return ['Orientação registrada para o agente (nada foi alterado no pedido).', [], nil] if fields.empty? || tiny_order_id.nil?

      if fields['cep']
        fields['cep'] = fields['cep'].gsub(/\D/, '')
        raise ArgumentError, "o CEP #{fields['cep']} não existe no ViaCEP" unless fields['cep'].size == 8 && Nfe::Ibge.lookup(fields['cep'])
      end
      correction = AddressCorrection.find_or_initialize_by(tiny_order_id: tiny_order_id)
      changes = fields.map { |field, value| { campo: field, antes: correction[field].presence, depois: value } }
      correction.assign_attributes(fields)
      correction.save!
      tail = fix.subject.include?('Emissão da nota') ? ' Na nota já emitida no Tiny, digite o mesmo valor e clique em "Já corrigi no Tiny".' : ' A próxima rodada já usa o endereço novo.'
      ["Endereço do pedido #{tiny_order_id} corrigido (#{fields.map { |k, v| "#{k}: #{v}" }.join(', ')}).#{tail}", changes, correction]
    end

    def learn_suggestion!(fix, note, done, user)
      label = AiFix::KINDS.dig(fix.kind, 0) || fix.kind
      body = ["Caso: #{fix.subject}.#{" #{context_for(fix)}" if context_for(fix).present?}",
              "O agente não conseguiu resolver: #{fix.summary}",
              ("Motivo que o agente deu: #{fix.reasoning}" if fix.reasoning.present?),
              "A equipe resolveu assim: #{done}",
              "Explicação da equipe: #{note}",
              'Em casos parecidos, faça o mesmo.'].compact
      AiRule.create!(title: "#{label}: #{fix.subject} (como resolver)", body: body.join("\n"), areas: fix.kind, source: 'aprendido',
                     ai_fix: fix, user: user, position: 1_000)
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
