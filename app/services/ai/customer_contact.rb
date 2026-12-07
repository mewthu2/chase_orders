module Ai
  # Quando o agente não consegue corrigir o endereço de um pedido do site sozinho, chama o cliente no WhatsApp
  # do suporte pedindo para confirmar o endereço (mensagem do "Agente Honey", que aparece no Atendimento WhatsApp).
  # Se o número do suporte estiver desconectado, o pedido fica na fila e a mensagem sai quando ele conectar.
  #
  # Quando o cliente responde, a IA lê a resposta: CEP que existe no ViaCEP vira a correção do endereço
  # (AddressCorrection, a próxima rodada cria o pedido no Correios) e o cliente recebe um obrigado. Resposta que
  # não dá para usar vira "Precisa de alguém" (com aviso para a equipe) e a conversa fica para o suporte.
  module CustomerContact
    module_function

    DEFAULT_MESSAGE = <<~TXT.strip
      Oi, {nome}! Aqui é do suporte da Chase 💛
      Estamos preparando o envio do seu pedido {pedido}, mas o Correios não reconheceu o CEP do endereço de entrega:

      {endereco}

      Pode confirmar o endereço completo, com rua, número, complemento, bairro, cidade e CEP? Assim seu pedido segue para o envio.
    TXT
    THANKS = 'Obrigado, %<nome>s! Atualizamos o endereço do pedido %<pedido>s para: %<endereco>s. Ele segue para o envio 💛'
    LOOKBACK = 5.days

    REPLY_SCHEMA = {
      type: 'object', additionalProperties: false,
      required: %w[action cep endereco numero complemento bairro cidade uf confidence reason],
      properties: {
        action: { type: 'string', enum: %w[corrigir sem_dados] },
        cep: { type: 'string' }, endereco: { type: 'string' }, numero: { type: 'string' }, complemento: { type: 'string' },
        bairro: { type: 'string' }, cidade: { type: 'string' }, uf: { type: 'string' },
        confidence: { type: 'number' }, reason: { type: 'string' }
      }
    }.freeze

    # fix: a AiFix "Não corrigiu"; address: endereço do pedido no Tiny; customer: { nome:, fone: }.
    def ask_address!(fix:, tiny_order_id:, address:, customer:, order_number: nil)
      setting = AiAgentSetting.current
      return unless setting.whatsapp_enabled

      contact = AiCustomerContact.find_or_initialize_by(tiny_order_id: tiny_order_id.to_s)
      return contact if contact.persisted? # um contato por pedido: nada de mandar a mesma pergunta de novo

      contact.assign_attributes(ai_fix: fix, order_number: order_number.presence || tiny_order_id.to_s,
                                customer_name: customer[:nome].to_s.strip.presence, address: address.to_h,
                                phone: Whatsapp::Phone.normalize(customer[:fone].presence || customer[:celular]))
      unless contact.phone
        contact.update!(status: 'sem_telefone', error: "Telefone do pedido: #{customer[:fone].presence || 'vazio'}")
        return contact
      end
      contact.status = 'aguardando_numero'
      contact.save!
      deliver!(contact)
    end

    # Manda a pergunta (ou deixa na fila se o número do suporte não estiver conectado).
    def deliver!(contact)
      connection = support_connection
      unless connection&.connected?
        contact.update!(status: 'aguardando_numero', error: connection ? 'WhatsApp do suporte desconectado' : 'Nenhum WhatsApp de suporte configurado')
        return contact
      end

      message = send_text!(connection, contact, render(AiAgentSetting.current.whatsapp_message.presence || DEFAULT_MESSAGE, contact), "ai-address-#{contact.id}")
      contact.update!(status: 'enviado', error: nil, sent_at: message.sent_at, conversation: message.conversation, message: message)
      contact
    end

    # Rotina do agente: manda o que esperava o número conectar e marca o que não saiu.
    def sweep!
      AiCustomerContact.where(status: 'aguardando_numero').where('created_at > ?', LOOKBACK.ago).find_each { |c| deliver!(c) }
      AiCustomerContact.where(status: 'enviado').includes(:message).find_each do |c|
        c.update!(status: 'falhou', error: "Envio: #{c.message.error_code}") if c.message && %w[failed uncertain].include?(c.message.state)
      end
    rescue StandardError => e
      Rails.logger.warn("[Ai::CustomerContact] #{e.class}: #{e.message}")
    end

    # Mensagem nova do cliente numa conversa em que o agente pediu o endereço.
    def reply_received(message)
      return unless message.direction == 'incoming' && !message.historical

      AiCustomerContact.where(conversation_id: message.conversation_id, status: %w[enviado respondeu]).pluck(:id).each do |id|
        AiCustomerReplyJob.set(wait: 90.seconds).perform_later(id)
      end
    end

    # Lê o que o cliente respondeu e corrige o endereço quando dá.
    def read_reply!(contact)
      return unless %w[enviado respondeu].include?(contact.status) && contact.conversation

      replies = contact.conversation.messages.where(direction: 'incoming').where('sent_at > ?', contact.sent_at).order(:sent_at, :id).to_a
      return if replies.empty? || replies.last.id == contact.reply_message_id

      contact.update!(status: 'respondeu', replied_at: replies.last.sent_at, reply_message_id: replies.last.id)
      text = replies.map { |m| m.body.presence || "[#{m.preview}]" }.join("\n")
      decision = OpenAi.json(system: reply_prompt, user: reply_input(contact, text), schema: REPLY_SCHEMA, name: 'customer_address')
      apply_reply!(contact, decision, text)
    rescue OpenAi::Failure => e
      log(contact, 'falhou', "Cliente respondeu no WhatsApp, mas a IA não conseguiu ler: #{e.message}")
    end

    def apply_reply!(contact, decision, text)
      cep = decision['cep'].to_s.gsub(/\D/, '')
      found = cep.size == 8 ? Nfe::Ibge.lookup(cep) : nil
      payload = { resposta: text, output: decision }
      if decision['action'] != 'corrigir' || !found || AiAgentSetting.below_minimum?(decision['confidence'])
        why = if decision['action'] != 'corrigir' then decision['reason']
              elsif !found then "o CEP #{cep.presence || 'informado'} não existe no ViaCEP"
              else 'confiança abaixo do mínimo configurado'
              end
        return log(contact, 'sem_alteracao', "O cliente do pedido #{contact.order_number} respondeu no WhatsApp, mas não deu para corrigir sozinho: #{why}. Confira a conversa.",
                   decision:, payload:)
      end

      before = (contact.address || {}).transform_keys(&:to_s)
      values = { 'cep' => cep, 'cidade' => found[:city], 'uf' => found[:state],
                 'bairro' => decision['bairro'].presence || found[:neighbourhood].presence,
                 'endereco' => decision['endereco'].presence, 'numero' => decision['numero'].presence,
                 'complemento' => decision['complemento'].presence }.compact
      correction = AddressCorrection.find_or_initialize_by(tiny_order_id: contact.tiny_order_id)
      changes = values.filter_map do |field, value|
        next if before[field].to_s.strip == value.to_s.strip && correction[field].blank?

        { campo: field, antes: correction[field].presence || before[field].presence, depois: value }
      end
      correction.assign_attributes(values)
      correction.save!
      contact.update!(status: 'resolvido', address: before.merge(values))
      log(contact, 'aplicada', "O cliente confirmou pelo WhatsApp: pedido #{contact.order_number} com CEP #{cep.sub(/(\d{5})(\d{3})/, '\1-\2')} " \
                               "(#{found[:city]}/#{found[:state]}). O Correios cria o pedido na próxima rodada.",
          decision:, payload:, changes:, record: correction)
      thank!(contact)
    end

    def thank!(contact)
      connection = support_connection
      return unless connection&.connected?

      body = format(THANKS, nome: contact.first_name || 'cliente', pedido: contact.order_number, endereco: contact.address_text)
      send_text!(connection, contact, body, "ai-address-ok-#{contact.id}")
    rescue StandardError => e
      Rails.logger.warn("[Ai::CustomerContact] obrigado não enviado (#{contact.id}): #{e.message}")
    end

    # Número escolhido nas configurações do agente; sem escolha, o que tem "Suporte" no nome.
    def support_connection
      id = AiAgentSetting.current.whatsapp_connection_id
      (id && Whatsapp::Connection.find_by(id: id)) || Whatsapp::Connection.where('name LIKE ?', '%uporte%').order(:id).first
    end

    def send_text!(connection, contact, body, nonce)
      message = nil
      connection.with_lock do
        message = connection.messages.find_by(client_nonce: nonce)
        unless message
          wa = Whatsapp::Contact.resolve!(connection, { 'remoteJid' => "#{contact.phone.delete_prefix('+')}@s.whatsapp.net" },
                                          name: contact.conversation_id ? nil : contact.customer_name)
          conversation = connection.conversations.find_or_create_by!(contact: wa)
          message = conversation.messages.create!(connection: connection, client_nonce: nonce, body: body, direction: 'outgoing',
                                                  state: 'queued', sent_at: Time.current, by_agent: true)
          conversation.update!(last_message_at: message.sent_at, last_message_preview: message.preview.truncate(180))
          # O agente de atendimento do WhatsApp não responde por cima: a conversa fica com o suporte.
          conversation.team_replied!(pause_agent: true)
        end
      end
      Whatsapp::SendJob.perform_later(message.id) if message.state == 'queued'
      message
    end

    def render(template, contact)
      template.gsub('{nome}', contact.first_name || '').gsub('{pedido}', contact.order_number.to_s)
              .gsub('{endereco}', contact.address_text).gsub(/Oi, !/, 'Oi!')
    end

    def log(contact, status, summary, decision: nil, payload: nil, changes: nil, record: nil)
      AiFix.log!(kind: 'endereco', status:, subject: AddressFixer.subject_for(contact.tiny_order_id), record:, source: 'cliente',
                 model: OpenAi.model, summary:, reasoning: decision&.dig('reason'), confidence: decision&.dig('confidence'),
                 field_changes: changes, payload:)
    end

    def reply_input(contact, text)
      <<~TXT
        Pedido #{contact.order_number}. O Correios recusou porque o CEP não existe.
        Endereço que o cliente tinha digitado no site:
        #{JSON.pretty_generate(contact.address || {})}

        Pedimos no WhatsApp para ele confirmar o endereço. Ele respondeu:
        """
        #{text}
        """
      TXT
    end

    def reply_prompt
      <<~PROMPT
        #{Knowledge.for(:endereco)}

        Você lê a resposta de um cliente que confirmou o endereço de entrega pelo WhatsApp.
        - action "corrigir" só quando a resposta traz um CEP (8 dígitos). Preencha os campos com o que o cliente
          escreveu; o que ele não mencionou fica vazio (string vazia), não copie do endereço antigo.
        - Sem CEP na resposta, resposta só de cumprimento, dúvida, reclamação ou que não é sobre o endereço:
          action "sem_dados" e explique em "reason", em português, curto.
        - Nunca invente CEP. confidence de 0 a 1.
      PROMPT
    end
  end
end
