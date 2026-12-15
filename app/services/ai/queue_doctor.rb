module Ai
  # Pedidos parados nas filas de integração (criação no Correios, emissão da nota, envio do XML), do site (Tiny 03),
  # do B2B (Tiny 02) e do atacado do Honey (Log02). O agente tenta corrigir seguindo as regras e o que já deu certo;
  # o que não resolve vira "Não corrigiu" (aviso à equipe e "Sugerir correção", que ensina o agente).
  #
  # Ordem de cada caso:
  #   1. espera normal ("indisponível para faturamento ou já faturado" = aguardando os Correios): não atua;
  #   2. erro de outro corretor (CEP inexistente, NCM vazio): fica com ele;
  #   3. endereço incompleto (bairro/número): completa pelo CEP (AddressDataFixer) e grava a AddressCorrection;
  #   4. o resto: a IA lê o erro, as regras da área "fila" (inclusive as aprendidas) e o histórico desse erro
  #      (quantos pedidos com ele passaram depois) e escolhe uma ação da lista fechada, conferida pelo Honey.
  #
  #   Ai::QueueDoctor.run_pending
  class QueueDoctor
    QUEUES = {
      'create_correios_order' => ['Criação no Correios (site)', 'TOKEN_TINY3_PRODUCTION'],
      'emission_invoice' => ['Emissão da nota (site)', 'TOKEN_TINY3_PRODUCTION'],
      'send_xml' => ['Envio do XML (site)', 'TOKEN_TINY3_PRODUCTION'],
      'create_correios_order_tiny2' => ['Criação no Correios (B2B)', 'TOKEN_TINY2_PRODUCTION'],
      'emission_invoice_tiny2' => ['Emissão da nota (B2B)', 'TOKEN_TINY2_PRODUCTION'],
      'send_xml_tiny2' => ['Envio do XML (B2B)', 'TOKEN_TINY2_PRODUCTION'],
      'create_correios_order_honey' => ['Criação no Correios (atacado Honey)', nil],
      'send_xml_honey' => ['Nota e XML (atacado Honey)', nil]
    }.freeze
    NOTE_KINDS = %w[emission_invoice emission_invoice_tiny2].freeze

    # Espera normal: o pedido está aguardando os Correios. Não atua nem avisa.
    WAITING = [/indispon(?:í|\\u00ed)vel para faturamento ou j(?:á|\\u00e1) faturado/i].freeze
    # Erros que outro corretor do agente já trata.
    OTHERS = [AddressFixer::CEP_ERROR, /NCM do SKU/].freeze
    ADDRESS_ERROR = /\b(bairro|n[uú]mero)\b.*(não presente|não foi preenchido|inválid)/i
    # Falha de conexão (o outro lado derrubou ou não respondeu): nunca é dado do pedido.
    CONNECTION_ERROR = /connection reset|ECONNRESET|ECONNREFUSED|SSL_read|SSL_connect|Net::(Read|Open)Timeout|execution expired|
                        end of file reached|EOFError|Timeout::Error|Failed to open TCP|getaddrinfo|\b50[234]\b/ix
    # Queda da fila inteira: nenhum sucesso nesse tempo e vários pedidos diferentes com erro de conexão.
    OUTAGE_WINDOW = 2.hours
    OUTAGE_MIN_ORDERS = 3
    RECOVERED_AFTER = 30.minutes
    # Erro de conexão num pedido só (os outros passam): a rotina tenta de novo; depois disso vai para a IA.
    CONNECTION_PATIENCE = 20

    LOOKBACK = 3.days
    MIN_TRIES = 3          # erro passageiro some sozinho nas rodadas seguintes
    MIN_AGE = 30.minutes
    RETRY_AFTER = 6.hours  # o mesmo caso não volta para a IA antes disso
    HISTORY = 30.days
    # Chave do pedido na fila, igual a order_key (order_correios_id, senão tiny_order_id, senão b2b_order_id).
    KEY_SQL = 'COALESCE(attempts.order_correios_id, attempts.tiny_order_id, attempts.b2b_order_id)'.freeze
    KEY_SQL_ARGS = Arel.sql(KEY_SQL)
    COLUMNS = %i[id kinds status error message order_correios_id tiny_order_id b2b_order_id id_nota_fiscal created_at].freeze

    Case = Struct.new(:kind, :key, :tiny_order_id, :b2b_order_id, :text, :tries, :since, keyword_init: true) do
      def label = QUEUES.dig(kind, 0)
      def token = QUEUES.dig(kind, 1)
      def note? = NOTE_KINDS.include?(kind)
      def ref = tiny_order_id ? "pedido Tiny #{tiny_order_id}" : "pedido de atacado ##{b2b_order_id}"
      def subject = "#{label} · #{ref}"
    end

    ACTIONS = %w[completar_endereco aguardar nenhuma].freeze
    SCHEMA = {
      type: 'object', additionalProperties: false, required: %w[diagnosis confidence action campo valor],
      properties: {
        diagnosis: { type: 'string' }, confidence: { type: 'number' },
        action: { type: 'string', enum: ACTIONS },
        campo: { type: 'string', enum: ['', 'bairro', 'numero', 'complemento', 'cep'] }, valor: { type: 'string' }
      }
    }.freeze

    def self.run_pending
      return unless AiAgentSetting.on?(:fila)

      doctor = new
      doctor.resolve_passed!
      down = doctor.outages!
      doctor.stuck.each do |c|
        next if down.include?(c.kind) && c.text.match?(CONNECTION_ERROR) # já avisado uma vez, pela fila inteira

        doctor.handle(c)
      rescue StandardError => e
        Rails.logger.warn("[Ai::QueueDoctor] #{c.subject}: #{e.class} #{e.message}")
      end
      refresh_radar!
    end

    # O que o radar mostra (Agente em ação e Agentes): os casos parados, sem chamar Tiny/Shopify na hora da tela
    # (a conferência "resolvido por outro caminho" só usa o que a rotina já conferiu). Fica num retrato no Redis,
    # renovado a cada rodada da rotina; sem retrato, calcula e guarda.
    RADAR_KEY = 'ai_queue_radar'.freeze
    RADAR_TTL = 15.minutes # a rotina (FixAddressDataJob, a cada ~10 min) renova antes de vencer

    def self.radar_cases
      cached = begin
        $redis.get(RADAR_KEY)
      rescue StandardError
        nil
      end
      return JSON.parse(cached).map { |h| Case.new(**h.symbolize_keys.merge(since: Time.zone.parse(h['since']))) } if cached

      refresh_radar!
    rescue JSON::ParserError, ArgumentError
      refresh_radar!
    end

    def self.refresh_radar!
      cases = new.stuck(skip_tried: false, live: false)
      begin
        $redis.set(RADAR_KEY, cases.map { |c| c.to_h.merge(since: c.since.iso8601) }.to_json, ex: RADAR_TTL.to_i)
      rescue StandardError
        nil
      end
      cases
    end

    # Caso em que a IA mandou aguardar a rotina: não volta para ela antes de RETRY_AFTER (chave no Redis).
    def self.wait_on_routine!(subject)
      $redis.set("ai_queue_wait:#{subject}", '1', ex: RETRY_AFTER.to_i)
    rescue StandardError
      nil
    end

    def self.waiting_on_routine?(subject)
      $redis.exists?("ai_queue_wait:#{subject}")
    rescue StandardError
      false
    end

    def self.connection_error?(text) = text.to_s.match?(CONNECTION_ERROR)

    def self.outage_subject(kind) = "#{QUEUES.dig(kind, 0)} · fila inteira fora do ar"

    def self.normalize(text) = text.to_s.gsub(/\d{4,}/, 'N').squish.first(140)
    # Os Correios mandam espaços "não quebráveis" (U+00A0) nessa mensagem: compara com os espaços normalizados.
    def self.waiting?(text)
      plain = text.to_s.gsub(/[[:space:]]+/, ' ')
      WAITING.any? { |re| plain.match?(re) }
    end

    # Pedidos cujo último passo na fila é erro, sem sucesso depois, com algumas tentativas e um tempo parado.
    # skip_tried: false traz também os casos que a IA já analisou (para o radar).
    # live: false não chama Tiny/Shopify (só usa a conferência já guardada): é o modo da tela.
    def stuck(now = Time.current, skip_tried: true, live: true)
      tried = AiFix.where(kind: 'fila').where('created_at > ?', RETRY_AFTER.ago).pluck(:subject).to_set
      QUEUES.keys.flat_map do |kind|
        # A fila do XML acumula dezenas de milhares de tentativas em poucos dias (a espera dos Correios repete a
        # cada rodada): o banco acha a última de cada pedido e só os candidatos (último passo com erro) vêm inteiros.
        recent = Attempt.where(kinds: kind).where('created_at > ?', LOOKBACK.ago)
        last_ids = recent.where("#{KEY_SQL} IS NOT NULL").group(Arel.sql(KEY_SQL)).maximum(:id).values
        lasts = Attempt.where(id: last_ids, status: %w[error fail]).select(*COLUMNS).to_a.select do |a|
          text = (a.message.presence || a.error).to_s
          text.present? && !self.class.waiting?(text) && OTHERS.none? { |re| text.match?(re) }
        end
        next [] if lasts.empty?

        keys = lasts.map { |a| order_key(a) }
        done = done_keys(kind, keys)
        keys -= done.to_a
        next [] if keys.empty?

        rows = recent.where("#{KEY_SQL} IN (?)", keys).order(:id).select(*COLUMNS).to_a
        rows.group_by { |a| order_key(a) }.slice(*keys).filter_map do |key, list|
          last = list.last
          next unless %w[error fail].include?(last.status)

          text = (last.message.presence || last.error).to_s
          next if text.blank? || self.class.waiting?(text) || OTHERS.any? { |re| text.match?(re) }

          streak = list.reverse.take_while { |a| %w[error fail].include?(a.status) }
          next if streak.size < MIN_TRIES || streak.last.created_at > now - MIN_AGE
          # A espera dos Correios vem intercalada com outros erros (ex.: o Tiny devolve o XML vazio, "Nenhuma tag
          # prod"): se a espera apareceu no meio das tentativas, o pedido está esperando, não travado.
          next if streak.any? { |a| self.class.waiting?(a.message.presence || a.error) }

          c = Case.new(kind:, key:, tiny_order_id: list.filter_map(&:tiny_order_id).last, b2b_order_id: list.filter_map(&:b2b_order_id).last,
                       text:, tries: streak.size, since: streak.last.created_at)
          next if c.tiny_order_id.nil? && c.b2b_order_id.nil?
          next if resolved_elsewhere!(c, last, now, live:)
          next if skip_tried && (tried.include?(c.subject) || self.class.waiting_on_routine?(c.subject))

          c
        end
      end
    end

    # Casos abertos ("Não corrigiu"/"Falhou") cujo pedido já passou na fila depois (alguém corrigiu, ex.: a nota
    # no Tiny, ou o erro sumiu): saem da lista do que precisa de alguém ("Resolvido depois").
    def resolve_passed!
      AiFix.where(kind: 'fila', status: AiFix::OPEN_STATUSES).where('created_at > ?', HISTORY.ago).find_each do |fix|
        kind = fix.payload.is_a?(Hash) ? fix.payload['fila'] : nil
        tiny_order_id = fix.subject[/pedido Tiny (\d+)/, 1]
        b2b_order_id = fix.subject[/pedido de atacado #(\d+)/, 1]
        next unless QUEUES.key?(kind) && (tiny_order_id || b2b_order_id)

        passed = Attempt.where(kinds: kind, status: :success).where('created_at > ?', fix.created_at)
        passed = tiny_order_id ? passed.where(tiny_order_id: tiny_order_id.to_i) : passed.where(b2b_order_id: b2b_order_id.to_i)
        AiFix.supersede!(kind: 'fila', subject: fix.subject) if passed.exists?
      end
    end

    # Filas em que nada passa há OUTAGE_WINDOW e vários pedidos caem em erro de conexão: é o serviço do outro lado
    # (Correios/Tiny) que está fora do ar, não os pedidos. Um aviso só por fila (com quantos pedidos e o erro), em
    # vez de um "Não corrigiu" por pedido; quando a fila volta a passar o aviso vira "Resolvido depois".
    def outages!(now = Time.current)
      QUEUES.keys.select do |kind|
        recent = Attempt.where(kinds: kind).where('created_at > ?', now - OUTAGE_WINDOW)
        subject = self.class.outage_subject(kind)
        # Voltou: passou algum pedido, ou as tentativas da última meia hora respondem sem erro de conexão (ex.: o XML
        # na espera normal dos Correios, que pode levar horas para ter um sucesso).
        latest = Attempt.where(kinds: kind).where('created_at > ?', now - RECOVERED_AFTER).pluck(:status, :message, :error)
        recovered = latest.any? && latest.none? { |_, message, error| self.class.connection_error?(message.presence || error) }
        if recovered || recent.where(status: :success).exists?
          AiFix.supersede!(kind: 'fila', subject:)
          next false
        end

        failed = recent.where(status: %w[error fail]).pluck(KEY_SQL_ARGS, :message, :error)
                       .select { |_, message, error| self.class.connection_error?(message.presence || error) }
        orders = failed.map(&:first).compact.uniq
        next false if orders.size < OUTAGE_MIN_ORDERS

        unless AiFix.where(kind: 'fila', subject:, status: AiFix::OPEN_STATUSES).exists?
          sample = failed.last.then { |_, message, error| (message.presence || error).to_s.truncate(140) }
          since = Attempt.where(kinds: kind, status: :success).maximum(:created_at)
          AiFix.log!(kind: 'fila', status: 'falhou', subject:, source: 'ia',
                     summary: "#{QUEUES.dig(kind, 0)}: a fila inteira está falhando por conexão (#{orders.size} pedidos nas últimas " \
                              "#{(OUTAGE_WINDOW / 1.hour).to_i}h, nenhum passou#{since ? "; o último passou em #{I18n.l(since, format: '%d/%m %H:%M')}" : ''}). " \
                              "Erro: #{sample}. Não é dado dos pedidos: é o serviço do outro lado fora do ar ou recusando a conexão. " \
                              'A rotina continua tentando; se durar, confira o endereço do serviço na configuração.',
                     payload: { fila: kind, erro: sample, pedidos: orders.first(50) })
        end
        true
      end
    rescue StandardError => e
      Rails.logger.warn("[Ai::QueueDoctor] verificação de queda: #{e.class} #{e.message}")
      []
    end

    def handle(c)
      return address!(c) if c.text.match?(ADDRESS_ERROR) && c.tiny_order_id && c.token
      # Erro de conexão num pedido só: a rotina tenta de novo sozinha. Não pede para alguém mexer no pedido.
      return self.class.wait_on_routine!(c.subject) if self.class.connection_error?(c.text) && c.tries <= CONNECTION_PATIENCE

      decide!(c)
    end

    # Pedidos (entre os candidatos) que já passaram nessa fila alguma vez. O erro pode ter sido gravado com o
    # número do Tiny e o sucesso com o do Correios: a busca olha as três colunas.
    def done_keys(kind, keys)
      return Set.new if keys.empty?

      # Uma consulta por coluna (cada uma no seu índice): com OR o MySQL varria todos os sucessos da fila.
      success = Attempt.where(kinds: kind, status: :success)
      %i[order_correios_id tiny_order_id b2b_order_id].flat_map do |col|
        success.where(col => keys).pluck(:order_correios_id, :tiny_order_id, :b2b_order_id)
      end.flatten.compact.to_set & keys.to_set
    end

    private

    def order_key(a) = a.order_correios_id.presence || a.tiny_order_id || a.b2b_order_id

    # A rotina parou de tentar há horas: o pedido pode ter saído da fila porque se resolveu por outro caminho.
    # Antes de dizer que precisa de alguém, o agente confere o pedido inteiro (Tiny, nota vinculada e Shopify).
    # Resolvido não é caso: sai do radar e o caso aberto vira "superado".
    STOPPED_AFTER = 3.hours
    CHECK_TTL = 1.hour
    OPEN = 'aberto'.freeze

    def resolved_elsewhere!(c, last, now, live: true)
      return false unless c.tiny_order_id && c.token && last.created_at < now - STOPPED_AFTER

      reason = live ? cached_check(c) { resolution(c, last) } : cached_check(c) { nil }
      return false if reason.blank? || reason == OPEN

      Rails.logger.info("[Ai::QueueDoctor] #{c.subject}: resolvido fora da fila (#{reason})")
      AiFix.supersede!(kind: 'fila', subject: c.subject)
      true
    end

    # Por que o pedido não está mais travado, ou OPEN. nil quando não deu para conferir (tenta de novo depois).
    def resolution(c, last)
      token = ENV.fetch(c.token)
      pedido = Tiny::Orders.obtain_order(token, c.tiny_order_id)&.dig(:pedido)
      return nil unless pedido.is_a?(Hash)

      situation = pedido[:situacao].to_s
      return "cancelado no Tiny" if situation.casecmp?('cancelado')
      return "#{situation.downcase} no Tiny" if %w[enviado entregue].include?(situation.downcase)

      if c.note? && pedido[:id_nota_fiscal].to_i.positive?
        note = Tiny::Invoices.obtain_invoice(pedido[:id_nota_fiscal], token)
        if Tiny::Invoices.authorized?(note)
          other = last.id_nota_fiscal.present? && last.id_nota_fiscal.to_s != pedido[:id_nota_fiscal].to_s
          return "#{other ? 'outra nota vinculada' : 'nota'} #{note[:numero]} autorizada no Tiny"
        end
      end

      shopify = c.token == 'TOKEN_TINY3_PRODUCTION' && pedido[:numero_ecommerce].present? ? shopify_state(pedido[:numero_ecommerce]) : nil
      return 'cancelado na Shopify' if shopify&.dig('cancelledAt').present?
      return 'enviado pela Shopify' if shopify&.dig('displayFulfillmentStatus') == 'FULFILLED'

      OPEN
    end

    SHOPIFY_STATE = <<~GRAPHQL.freeze
      query QueueOrder($query: String!) { orders(first: 1, query: $query) { nodes { cancelledAt displayFulfillmentStatus } } }
    GRAPHQL

    def shopify_state(number)
      session = ShopifyAPI::Auth::Session.new(shop: Ai::ChatTools::SHOP, access_token: ENV.fetch('CHASE_ORDERS_TOKEN'))
      response = ShopifyAPI::Clients::Graphql::Admin.new(session:)
                                                     .query(query: SHOPIFY_STATE, variables: { query: "name:##{number.to_s.delete('#')}" })
      response.body.dig('data', 'orders', 'nodes', 0)
    rescue StandardError => e
      Rails.logger.warn("[Ai::QueueDoctor] Shopify #{number}: #{e.message}")
      nil
    end

    def cached_check(c)
      key = "ai_queue_check:#{c.subject}"
      cached = begin
        $redis.get(key)
      rescue StandardError
        nil
      end
      return cached if cached

      value = yield
      begin
        $redis.set(key, value, ex: CHECK_TTL.to_i) if value.present?
      rescue StandardError
        nil
      end
      value
    rescue StandardError => e
      Rails.logger.warn("[Ai::QueueDoctor] conferência do #{c.ref}: #{e.message}")
      nil
    end

    # Regra: endereço incompleto se completa pelo CEP (o mesmo que a rotina faz na criação no Correios).
    def address!(c)
      return note_address!(c) if c.note?

      address = tiny_address(c)
      return log!(c, 'sem_alteracao', "Não consegui ler o endereço do #{c.ref} no Tiny. Erro na fila: #{c.text}") unless address

      correction = AddressCorrection.for(c.tiny_order_id)
      before = correction&.attributes&.slice('bairro', 'numero', 'endereco') || {}
      correction = AddressDataFixer.apply!(c.tiny_order_id, address) || correction
      filled = correction ? correction.attributes.slice('bairro', 'numero', 'endereco').compact_blank : {}
      changes = filled.filter_map { |k, v| { campo: k, antes: before[k].presence || address[k.to_sym].presence, depois: v } unless before[k] == v }

      if filled.empty?
        return log!(c, 'sem_alteracao', "#{c.label}: o endereço do #{c.ref} está incompleto e não achei bairro/número pelo CEP " \
                                        "#{address[:cep]}. Erro: #{c.text}")
      end

      log!(c, 'aplicada', "#{c.label}: completei o endereço do #{c.ref} pelo CEP (#{filled.map { |k, v| "#{k} \"#{v}\"" }.join(', ')}). " \
                          'A próxima rodada já usa o endereço novo.', changes:, record: correction)
    end

    # Nota recusada por endereço incompleto: a nota usa o endereço do CLIENTE (destinatário), que no Tiny pode
    # estar vazio mesmo com o endereço de entrega completo. O que falta no cliente vem da entrega do mesmo pedido;
    # o resto, pelo CEP. A nota já existe no Tiny e a API dele não altera nota: o dado certo fica pronto e alguém
    # digita lá.
    def note_address!(c)
      pedido = tiny_order(c)
      client = address_of(pedido&.dig(:cliente))
      delivery = address_of(pedido&.dig(:endereco_entrega))
      base = client || delivery
      return log!(c, 'sem_alteracao', "Não consegui ler o endereço do #{c.ref} no Tiny. Erro na fila: #{c.text}") unless base

      found = {}
      sources = []
      if client && delivery
        %i[bairro numero].each do |field|
          next unless client[field].blank? && delivery[field].present?

          found[field] = delivery[field]
          sources << "#{field} pelo endereço de entrega"
        end
      end
      result = AddressDataFixer.new(base.merge(found)).call
      result.changes.slice(:bairro, :numero).each { |field, value| found[field] ||= value }
      sources.concat(result.sources)

      if found.empty?
        return log!(c, 'sem_alteracao', "#{c.label}: o endereço do #{c.ref} está incompleto e não achei bairro/número pelo CEP " \
                                        "#{base[:cep]} nem no endereço de entrega. Erro: #{c.text}")
      end

      # A correção segura a emissão e mostra o que digitar com o botão "Já corrigi no Tiny" (InvoiceEmissionAddressHold).
      correction = AddressCorrection.find_or_initialize_by(tiny_order_id: c.tiny_order_id.to_s)
      found.each { |field, value| correction[field] = value if correction[field].blank? }
      correction.save! if correction.changed?
      text = found.map { |k, v| "#{k} \"#{v}\"" }.join(', ')
      changes = found.map { |k, v| { campo: k.to_s, antes: base[k].presence, depois: v } }
      log!(c, 'sem_alteracao', "#{c.label}: o Tiny recusou a nota do #{c.ref} porque o endereço do cliente está incompleto: " \
                               "o certo é #{text} (#{sources.join('; ')}). A API do Tiny não altera nota: corrija o cliente na nota " \
                               'no Tiny e clique em "Já corrigi no Tiny".', changes:, record: correction)
    end

    def decide!(c)
      context = case_context(c)
      answer = OpenAi.json(system: system_prompt, user: "PEDIDO PARADO NA FILA:\n#{JSON.pretty_generate(context)}", schema: SCHEMA, name: 'queue_fix')
      action = AiAgentSetting.below_minimum?(answer['confidence']) ? 'nenhuma' : answer['action']
      opts = { reasoning: answer['diagnosis'], confidence: answer['confidence'], payload: { input: context, output: answer } }

      case action
      when 'completar_endereco'
        done = fill_field(c, answer['campo'], answer['valor'])
        return log!(c, c.note? ? 'sem_alteracao' : 'aplicada', done[:text], changes: done[:changes], record: done[:record], **opts) if done

        log!(c, 'sem_alteracao', "#{c.label} (#{c.ref}): a IA sugeriu #{answer['campo']} \"#{answer['valor']}\", mas o Honey não confirmou esse valor. #{answer['diagnosis']}", **opts)
      when 'aguardar'
        # Não é correção (não entra em Correções nem conta como corrigido): só dá tempo para a rotina.
        self.class.wait_on_routine!(c.subject)
        nil
      else
        log!(c, 'sem_alteracao', "#{c.label} (#{c.ref}): #{answer['diagnosis']}", **opts)
      end
    rescue OpenAi::Failure => e
      log!(c, 'falhou', "#{c.label} (#{c.ref}): #{e.message}")
    end

    # Ação da IA conferida: só campos de endereço de pedido do Tiny; CEP tem de existir no ViaCEP.
    def fill_field(c, field, value)
      value = value.to_s.strip
      return nil unless c.tiny_order_id && %w[bairro numero complemento cep].include?(field) && value.present?

      if field == 'cep'
        value = value.gsub(/\D/, '')
        return nil unless value.size == 8 && Nfe::Ibge.lookup(value)
      end
      correction = AddressCorrection.find_or_initialize_by(tiny_order_id: c.tiny_order_id.to_s)
      before = correction[field]
      return nil if before.to_s == value

      correction[field] = value.first(120)
      correction.save!
      note = c.note? ? ' A API do Tiny não altera nota: digite esse valor na nota no Tiny e clique em "Já corrigi no Tiny".' : ' A próxima rodada já usa o endereço novo.'
      { text: "#{c.label} (#{c.ref}): #{field} \"#{value}\" gravado na correção do endereço.#{note}",
        changes: [{ campo: field, antes: before.presence, depois: value }], record: correction }
    end

    def tiny_address(c)
      pedido = tiny_order(c)
      pedido && (address_of(pedido[:endereco_entrega]) || address_of(pedido[:cliente]))
    end

    def tiny_order(c) = Tiny::Orders.obtain_order(ENV.fetch(c.token), c.tiny_order_id)&.dig(:pedido)

    def address_of(data)
      data.presence && data.to_h.symbolize_keys.slice(:endereco, :numero, :complemento, :bairro, :cep, :cidade, :uf)
    end

    # "O que já deu certo": quantos pedidos com o mesmo erro, nesta fila, passaram depois.
    def history(c)
      pattern = self.class.normalize(c.text)
      rows = Attempt.where(kinds: c.kind, status: %i[error fail]).where('created_at > ?', HISTORY.ago).order(id: :desc).limit(5_000)
                    .pluck(:order_correios_id, :tiny_order_id, :b2b_order_id, :message, :error)
      keys = rows.select { |r| self.class.normalize(r[3].presence || r[4]) == pattern }.map { |r| r[0].presence || r[1] || r[2] }.uniq - [c.key]
      passed = keys.empty? ? 0 : done_keys(c.kind, keys).count { |k| keys.include?(k) }
      fixes = AiFix.where(kind: 'fila', status: 'aplicada').where('summary LIKE ?', "%#{c.label}%").order(id: :desc).limit(5).pluck(:summary)
      { pedidos_com_o_mesmo_erro: keys.size, passaram_depois: passed, correcoes_que_deram_certo: fixes }
    end

    def case_context(c)
      address = c.tiny_order_id && c.token ? (tiny_address(c) rescue nil) : nil
      correction = c.tiny_order_id && AddressCorrection.for(c.tiny_order_id)
      { fila: c.label, pedido: c.ref, erro: c.text, tentativas_com_erro: c.tries, parado_desde: c.since.iso8601,
        endereco_no_tiny: address, correcao_de_endereco_no_honey: correction&.attributes&.slice('cep', 'endereco', 'numero', 'complemento', 'bairro', 'cidade', 'uf')&.compact_blank,
        erro_de_conexao: self.class.connection_error?(c.text), conferencia_do_cep: cep_check(address&.merge(correction&.attributes&.slice('cep', 'endereco', 'cidade', 'uf')&.compact_blank&.symbolize_keys || {})),
        historico_deste_erro: history(c) }
    end

    # O CEP do pedido conferido no ViaCEP (que segue a base dos Correios), para a IA não adivinhar. Quando o CEP não
    # existe ou é de outra cidade, vão junto os CEPs da rua na cidade do pedido (busca por endereço do ViaCEP).
    def cep_check(address)
      return nil unless address

      cep = address[:cep].to_s.gsub(/\D/, '')
      return { cep: address[:cep], existe: false, motivo: 'não tem 8 números' }.merge(candidates(address)) if cep.size != 8

      via = viacep("#{cep}/json/")
      return { cep:, existe: nil, motivo: 'ViaCEP não respondeu' } if via.nil?
      return { cep:, existe: false }.merge(candidates(address)) if via['erro'].present?

      same_city = plain(via['localidade']) == plain(address[:cidade]) && plain(via['uf']) == plain(address[:uf])
      result = { cep:, existe: true, cidade: via['localidade'], uf: via['uf'], logradouro: via['logradouro'].presence, bairro: via['bairro'].presence,
                 cep_unico_da_cidade: via['logradouro'].blank?, mesma_cidade_do_pedido: same_city }
      same_city ? result : result.merge(candidates(address))
    end

    def candidates(address)
      street = address[:endereco].to_s.sub(/\s*,.*\z/, '').sub(/\s+\d+\s*\z/, '').sub(AddressDataFixer::STREET_TYPES, '').strip
      uf = address[:uf].to_s.upcase
      city = address[:cidade].to_s
      return {} if street.size < 3 || uf.size != 2 || city.size < 3

      rows = Array(viacep("#{ERB::Util.url_encode(uf)}/#{ERB::Util.url_encode(city)}/#{ERB::Util.url_encode(street)}/json/"))
      { ceps_da_rua: rows.select { |r| r.is_a?(Hash) && r['cep'].present? }.map { |r| r.slice('cep', 'logradouro', 'complemento', 'bairro') }.first(15) }
    end

    def viacep(path)
      response = HTTParty.get("https://viacep.com.br/ws/#{path}", timeout: 8, headers: { 'Accept' => 'application/json' })
      response.success? ? JSON.parse(response.body) : nil
    rescue StandardError
      nil
    end

    def plain(text) = I18n.transliterate(text.to_s).downcase.squish

    def log!(c, status, summary, changes: nil, record: nil, reasoning: nil, confidence: nil, payload: nil)
      AiFix.log!(kind: 'fila', status:, subject: c.subject, source: 'ia', record:, summary:, field_changes: changes,
                 reasoning:, confidence:, model: (OpenAi.model if payload), payload: (payload || {}).merge(fila: c.kind, erro: c.text))
    end

    def system_prompt
      <<~PROMPT
        Você é o agente de completude de pedidos do Honey (Chase Brasil). Um pedido está parado numa fila de integração
        (criação no Correios, emissão da nota ou envio do XML) com o mesmo erro há várias tentativas.
        Diagnostique a causa e escolha UMA ação. Siga as regras; elas valem mais do que seu conhecimento geral. As regras
        "Aprendido com a equipe" mostram como a equipe resolveu casos parecidos: faça igual quando o caso for o mesmo.
        Use historico_deste_erro: se muitos pedidos com o mesmo erro passaram depois sem ninguém mexer, é passageiro.
        Erro de conexão (erro_de_conexao true: "Connection reset", ECONNRESET, SSL_read, timeout) é o serviço do outro
        lado caindo, NUNCA dado do pedido: não culpe CEP, endereço ou nota por ele.
        CEP: só diga que um CEP não existe ou está errado se conferencia_do_cep mostrar isso (existe false ou
        mesma_cidade_do_pedido false). Cidade pequena com CEP único (cep_unico_da_cidade true) é válida. Quando o CEP
        estiver errado, procure o certo em conferencia_do_cep.ceps_da_rua (mesma rua e, se der, mesmo bairro/faixa de
        número) e use completar_endereco com campo cep; sem candidato seguro, diga na diagnosis quais CEPs achou.

        #{Knowledge.for(:fila, :endereco)}

        Ações (o Honey confere antes de gravar):
        - completar_endereco: grava um campo do endereço do pedido (campo: bairro, numero, complemento ou cep; valor: o certo).
          Só use com dado que você tem certeza pelo endereço do pedido ou pela regra. CEP precisa existir.
        - aguardar: erro passageiro (instabilidade dos Correios/Tiny, timeout, erro 500 genérico) que a rotina resolve sozinha.
          Se tentativas_com_erro já for alto (mais de 20), não é passageiro: use nenhuma e explique.
        - nenhuma: não há correção segura; alguém da equipe precisa resolver.
        Sem campo/valor, mande "" nos dois.
        diagnosis: em português simples, uma ou duas frases com a causa e o que alguém precisa fazer se a IA não resolver.
        confidence: 0 a 1.
      PROMPT
    end
  end
end
