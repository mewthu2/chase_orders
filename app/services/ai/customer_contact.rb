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
    TRACKING = 'Oi, %<nome>s! Boa notícia: o pedido %<pedido>s já foi postado nos Correios 💛%<codigo>s'
    TRACKING_CODE = ' Código de rastreio: %<codigo>s. Acompanhe em https://rastreamento.correios.com.br'
    LOOKBACK = 5.days

    # Cuidados para o número não ser banido (a Evolution não é a API oficial do WhatsApp): o agente só puxa
    # conversa em horário comercial, uma de cada vez, com intervalo aleatório entre elas e limite por dia;
    # confere antes se o número tem WhatsApp e mostra "digitando…" antes de mandar.
    WINDOW_DAYS = (1..6) # segunda a sábado
    WINDOW_HOURS = (9...19)
    MIN_GAP = 6.minutes
    MAX_JITTER = 5.minutes
    DAILY_CAP = 25
    MAX_TRIES = 2
    FOLLOW_FOR = 10.days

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
        log(contact, 'sem_alteracao', "Pedido #{contact.order_number}: o agente ia pedir ao cliente para confirmar o endereço, mas o pedido não tem telefone (#{customer[:fone].presence || 'vazio'}). Corrija o endereço ou fale com o cliente.")
        return contact
      end
      contact.status = 'aguardando_numero'
      contact.save!
      AiCustomerContactPumpJob.kick
      contact
    end

    # Manda a próxima pergunta da fila, se já pode (horário, intervalo, limite do dia, número conectado).
    # Devolve quando tentar de novo (nil: fila vazia).
    def pump!
      queue = AiCustomerContact.where(status: 'aguardando_numero').where('created_at > ?', LOOKBACK.ago).order(:id)
      queue.each { |c| resent_by_team!(c) || conclude_if_moved_on!(c) }
      contact = queue.reload.first
      return nil unless contact

      wait = wait_before_next
      if wait.positive?
        queue.update_all(error: blocked_reason, updated_at: Time.current)
        alert_disconnected!(queue) unless support_connection&.connected?
        return wait
      end

      deliver!(contact)
      queue.exists? ? MIN_GAP + rand(MAX_JITTER.to_i).seconds : nil
    end

    # Quanto falta para poder puxar a próxima conversa (0: pode agora).
    def wait_before_next(now = Time.current)
      connection = support_connection
      return 30.minutes unless connection&.connected?
      return next_window(now) - now unless in_window?(now)
      return next_window(now.tomorrow.beginning_of_day) - now if sent_today(now) >= DAILY_CAP

      last = AiCustomerContact.where.not(sent_at: nil).maximum(:sent_at)
      last && last > now - MIN_GAP ? (last + MIN_GAP) - now : 0
    end

    def blocked_reason(now = Time.current)
      connection = support_connection
      return (connection ? 'WhatsApp do suporte desconectado' : 'Nenhum WhatsApp de suporte configurado') unless connection&.connected?
      return 'Fora do horário (segunda a sábado, das 9h às 19h): sai no próximo horário' unless in_window?(now)
      return "Limite de #{DAILY_CAP} conversas por dia atingido: sai amanhã" if sent_today(now) >= DAILY_CAP

      'Na fila: uma conversa de cada vez, com intervalo entre elas'
    end

    # Fila parada porque o WhatsApp do suporte caiu: avisa a equipe (o AiAlert repete no máximo a cada 24h).
    def alert_disconnected!(queue)
      connection = support_connection
      why = connection ? "o WhatsApp \"#{connection.name}\" está desconectado" : 'nenhum WhatsApp de suporte está configurado'
      AiFix.log!(kind: 'endereco', status: 'falhou', subject: 'WhatsApp do suporte', source: 'cliente',
                 summary: "#{queue.count} cliente(s) esperando a pergunta do endereço, mas #{why}. Reconecte o número para a fila andar.")
    end

    def in_window?(time) = WINDOW_DAYS.cover?(time.wday) && WINDOW_HOURS.cover?(time.hour)

    def next_window(time)
      day = time
      day = day.tomorrow.beginning_of_day until WINDOW_DAYS.cover?(day.wday) && day.hour < WINDOW_HOURS.last
      start = day.change(hour: WINDOW_HOURS.first)
      [start, time].max + rand(10.minutes.to_i).seconds
    end

    def sent_today(now) = AiCustomerContact.where(sent_at: now.beginning_of_day..now).count

    # Manda a pergunta (ou deixa na fila se o número do suporte não estiver conectado).
    def deliver!(contact)
      connection = support_connection
      unless connection&.connected?
        contact.update!(status: 'aguardando_numero', error: connection ? 'WhatsApp do suporte desconectado' : 'Nenhum WhatsApp de suporte configurado')
        return contact
      end

      jid = whatsapp_jid(connection, contact.phone)
      unless jid
        contact.update!(status: 'sem_telefone', error: 'Esse telefone não tem WhatsApp')
        log(contact, 'sem_alteracao', "Pedido #{contact.order_number}: o telefone do cliente (#{contact.phone}) não tem WhatsApp, então o agente não conseguiu pedir a confirmação do endereço. Corrija o endereço ou ligue para o cliente.")
        return contact
      end

      contact.increment!(:send_tries)
      message = send_text!(connection, contact, render(AiAgentSetting.current.whatsapp_message.presence || DEFAULT_MESSAGE, contact),
                           "ai-address-#{contact.id}-#{contact.send_tries}", jid: jid)
      contact.update!(status: 'enviado', error: nil, sent_at: message.sent_at, conversation: message.conversation, message: message)
      contact
    end

    # Rotina do agente: manda o que esperava o número conectar e marca o que não saiu.
    def sweep!
      AiCustomerContact.where(status: %w[aguardando_numero falhou]).where.not(message_id: nil).find_each { |c| resent_by_team!(c) }
      AiCustomerContact.where(status: 'enviado').includes(:message).find_each do |c|
        next unless c.message && %w[failed uncertain].include?(c.message.state)

        # Recusado pela Evolution antes de sair (ex.: número no formato errado): volta para a fila uma vez.
        if c.message.state == 'failed' && c.send_tries < MAX_TRIES
          c.update!(status: 'aguardando_numero', error: "Nova tentativa: #{c.message.error_code}")
        else
          c.update!(status: 'falhou', error: "Envio: #{c.message.error_code}")
          log(c, 'falhou', "Pedido #{c.order_number}: a mensagem pedindo a confirmação do endereço não saiu no WhatsApp do suporte (#{c.message.error_code}). Fale com o cliente.")
        end
      end
      # Esperando o cliente, mas a nota do pedido já saiu (alguém resolveu): concluído.
      AiCustomerContact.where(status: %w[enviado respondeu]).find_each do |c|
        follow = OrderFollow.new(c.tiny_order_id)
        conclude!(c, follow) if follow.done?
      end
      AiCustomerContactPumpJob.kick if AiCustomerContact.where(status: 'aguardando_numero').exists?
      follow!
      notify_tracking!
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

    # Acompanha os pedidos com endereço corrigido (pelo agente, pela equipe ou pelo cliente no WhatsApp) até a
    # nota emitida: grava a etapa no contato do cliente, avisa a equipe (uma vez por etapa) quando uma etapa
    # trava e registra quando a nota sai (aí o caso termina).
    def follow!
      fixed = AiFix.where(kind: 'endereco', status: 'aplicada', source: %w[ia equipe cliente])
                   .where('created_at > ?', FOLLOW_FOR.ago).distinct.pluck(:subject)
      done = AiFix.where(kind: 'endereco', status: 'aplicada', subject: fixed).select(&:tracked?).map(&:subject)
      (fixed - done).each do |subject|
        tiny_order_id = subject[/\d{6,}/] or next
        follow_one!(tiny_order_id, subject)
      end
    end

    def follow_one!(tiny_order_id, subject)
      follow = OrderFollow.new(tiny_order_id)
      step = follow.current
      contact = AiCustomerContact.find_by(tiny_order_id: tiny_order_id)
      number = contact&.order_number || tiny_order_id
      if step.nil?
        conclude!(contact, follow) if contact
        AiFix.supersede!(kind: 'endereco', subject:) # avisos de etapa travada e "Não corrigiu" antigos desse pedido
        # Não é uma correção nova: marca a correção do endereço (fica uma linha só em Correções).
        return AiFix.where(kind: 'endereco', status: 'aplicada', subject:, source: %w[ia equipe cliente]).find_each do |fix|
          fix.update!(payload: (fix.payload || {}).merge('nota_em' => Time.current.iso8601))
        end
      end

      contact.update!(follow_stage: step[:key]) if contact && contact.follow_stage != step[:key]
      return unless follow.stuck?
      return if AiFix.where(subject:, source: 'acompanhamento', status: 'sem_alteracao').where('summary LIKE ?', "%#{step[:label]}%").exists?

      AiFix.log!(kind: 'endereco', status: 'sem_alteracao', subject:, source: 'acompanhamento',
                 summary: "Pedido #{number} (endereço corrigido) travou na etapa \"#{step[:label]}\" depois de #{step[:tries]} tentativa(s): #{step[:error]}")
    end

    # Nota do pedido emitida: o caso está concluído (sai do radar e a conversa não é mais acompanhada).
    def conclude!(contact, follow)
      contact.update!(status: 'concluido', follow_stage: 'nota', tracking_code: follow.tracking, followed_at: Time.current)
    end

    # Cliente com quem o agente conversou e cujo pedido já tem código de rastreio (depois da nota, que conclui o
    # caso): recebe o código no WhatsApp (uma vez, em horário comercial). Número do suporte caído: avisa a equipe.
    # Desligado por decisão do dono (2026-12-07): por enquanto o cliente não recebe o rastreio pelo agente.
    # Para ligar: AI_TRACKING_NOTICE=on no Heroku.
    def notify_tracking!(now = Time.current)
      return unless ENV['AI_TRACKING_NOTICE'] == 'on'

      pending = AiCustomerContact.where(status: 'concluido', follow_stage: %w[nota rastreio]).where.not(conversation_id: nil)
                                 .where('followed_at > ?', LOOKBACK.ago).to_a
      pending.each do |contact|
        next if contact.tracking_code.present?

        code = OrderFollow.new(contact.tiny_order_id).tracking
        contact.update!(tracking_code: code) if code
      end
      pending.select! { |contact| contact.tracking_code.present? }
      return if pending.empty?

      connection = support_connection
      unless connection&.connected?
        why = connection ? "o WhatsApp \"#{connection.name}\" está desconectado" : 'nenhum WhatsApp de suporte está configurado'
        return AiFix.log!(kind: 'endereco', status: 'falhou', subject: 'WhatsApp do suporte', source: 'cliente',
                          summary: "#{pending.size} cliente(s) esperando o aviso do código de rastreio, mas #{why}. Reconecte o número.")
      end
      return unless in_window?(now)

      pending.each do |contact|
        nonce = "ai-address-track-#{contact.id}"
        next if connection.messages.exists?(client_nonce: nonce)

        code = format(TRACKING_CODE, codigo: contact.tracking_code)
        send_text!(connection, contact, format(TRACKING, nome: contact.first_name || 'cliente', pedido: contact.order_number, codigo: code), nonce)
      end
    end

    # A equipe reenviou a pergunta pela tela de conversas e ela saiu: o agente não manda de novo e passa a
    # esperar a resposta do cliente.
    def resent_by_team!(contact)
      message = contact.message
      return false unless message && %w[sent delivered read].include?(message.state)

      contact.update!(status: 'enviado', error: nil, sent_at: message.sent_at, conversation_id: message.conversation_id)
      true
    end

    # Pedido que já foi criado no Correios (alguém corrigiu o endereço) não precisa mais da pergunta ao cliente;
    # se a nota já saiu, está concluído.
    def conclude_if_moved_on!(contact)
      follow = OrderFollow.new(contact.tiny_order_id)
      if follow.done?
        conclude!(contact, follow)
      elsif follow.steps.first[:done]
        contact.update!(status: 'concluido', follow_stage: follow.current[:key],
                        error: 'O pedido já foi criado no Correios: não precisou perguntar ao cliente')
      end
    end

    # Número escolhido nas configurações do agente; sem escolha, o que tem "Suporte" no nome.
    def support_connection
      id = AiAgentSetting.current.whatsapp_connection_id
      (id && Whatsapp::Connection.find_by(id: id)) || Whatsapp::Connection.listed.where('name LIKE ?', '%uporte%').order(:id).first
    end

    # O endereço do número no WhatsApp, como a Evolution conhece (celular antigo vem sem o nono dígito).
    # nil: o número não tem WhatsApp.
    def whatsapp_jid(connection, phone)
      found = connection.gateway.check_numbers([phone.delete_prefix('+')]).first || {}
      found['exists'] && Whatsapp::Phone.individual_jid?(found['jid']) ? found['jid'] : nil
    end

    def send_text!(connection, contact, body, nonce, jid: nil)
      message = nil
      connection.with_lock do
        message = connection.messages.find_by(client_nonce: nonce)
        unless message
          conversation = contact.conversation if contact.conversation&.connection_id == connection.id && jid.nil?
          unless conversation
            wa = Whatsapp::Contact.resolve!(connection, { 'remoteJid' => jid || "#{contact.phone.delete_prefix('+')}@s.whatsapp.net" },
                                            name: contact.conversation_id ? nil : contact.customer_name)
            conversation = connection.conversations.find_or_create_by!(contact: wa)
          end
          # O job pode ter carregado o contato antes da finalização automática.
          conversation.lock!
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
