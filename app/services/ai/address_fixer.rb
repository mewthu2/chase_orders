require 'erb'

module Ai
  # Pedidos do site (Log03) que o Correios recusou porque o CEP não existe (motivo gravado pelo CepDiagnosis).
  # A IA lê o endereço do pedido e os CEPs reais da rua no ViaCEP e escolhe o CEP certo; o Honey confere que
  # esse CEP existe, é da mesma cidade/UF e está entre os da rua, e grava uma AddressCorrection. A próxima
  # rodada da criação no Correios já usa o endereço corrigido.
  #
  # Não mexe em correção feita à mão (AddressCorrection com CEP) nem inventa CEP: sem candidato seguro, só registra.
  #
  #   Ai::AddressFixer.run_pending            # todos os pedidos parados por CEP
  #   Ai::AddressFixer.call(attempt, address) # um pedido (address: endereço de entrega do Tiny)
  class AddressFixer
    VIACEP = 'https://viacep.com.br/ws'.freeze
    TIMEOUT = 8
    CEP_ERROR = /\ACEP .*não existe nos Correios/
    KIND = 'create_correios_order'.freeze
    LOOKBACK = 3.days
    RETRY_AFTER = 6.hours

    def self.run_pending
      return unless AiAgentSetting.on?(:endereco) && OpenAi.configured?

      pending.each do |attempt|
        pedido = Tiny::Orders.obtain_order(ENV.fetch('TOKEN_TINY3_PRODUCTION'), attempt.tiny_order_id)&.dig(:pedido)
        address = pedido && (pedido[:endereco_entrega].presence || pedido[:cliente])
        next if address.blank?

        address = address.slice(:endereco, :numero, :complemento, :bairro, :cep, :cidade, :uf)
        fix = call(attempt, address)
        # Não achou correção segura: chama o cliente no WhatsApp do suporte para confirmar o endereço.
        if fix&.status == 'sem_alteracao'
          CustomerContact.ask_address!(fix: fix, tiny_order_id: attempt.tiny_order_id, address: address,
                                       customer: (pedido[:cliente] || {}).slice(:nome, :fone, :celular),
                                       order_number: pedido[:numero_ecommerce].presence || pedido[:numero])
        end
      rescue StandardError => e
        Rails.logger.warn("[Ai::AddressFixer] pedido #{attempt.tiny_order_id}: #{e.message}")
      end
    end

    # Último erro de cada pedido ainda não criado, quando o motivo é CEP inexistente e ninguém corrigiu o CEP.
    def self.pending
      latest = Attempt.where(kinds: KIND).where('created_at >= ?', LOOKBACK.ago).where.not(tiny_order_id: nil)
                      .order(:id).group_by(&:tiny_order_id).values.map(&:last)
      latest = latest.select { |a| a.status == 'error' && a.message.to_s.match?(CEP_ERROR) }
      return [] if latest.empty?

      ids = latest.map(&:tiny_order_id)
      created = Attempt.where(kinds: KIND, status: :success, tiny_order_id: ids).pluck(:tiny_order_id).to_set
      with_cep = AddressCorrection.where(tiny_order_id: ids.map(&:to_s)).where.not(cep: [nil, '']).pluck(:tiny_order_id).to_set
      tried = AiFix.where(kind: 'endereco', subject: ids.map { |id| subject_for(id) }).where('created_at > ?', RETRY_AFTER.ago).pluck(:subject).to_set
      latest.reject { |a| created.include?(a.tiny_order_id) || with_cep.include?(a.tiny_order_id.to_s) || tried.include?(subject_for(a.tiny_order_id)) }
    end

    def self.subject_for(tiny_order_id) = "Pedido Tiny #{tiny_order_id}"

    def self.call(attempt, address) = new(attempt, address).call

    def initialize(attempt, address)
      @attempt = attempt
      @address = address.to_h.transform_keys(&:to_s).transform_values { |v| v.to_s.strip }
      @subject = self.class.subject_for(attempt.tiny_order_id)
    end

    def call
      candidates = street_candidates
      if candidates.empty?
        return log('sem_alteracao', "Não achei a rua \"#{@address['endereco']}\" em #{place} no ViaCEP: sem CEP seguro para trocar.")
      end

      decision = OpenAi.json(system: system_prompt, user: user_prompt(candidates), schema: SCHEMA, name: 'address_fix')
      cep = decision['cep'].to_s.gsub(/\D/, '')
      chosen = candidates.find { |row| row['cep'].to_s.gsub(/\D/, '') == cep }
      payload = { input: { endereco: @address, motivo: @attempt.message, candidatos: candidates }, output: decision }

      if decision['action'] == 'corrigir' && AiAgentSetting.below_minimum?(decision['confidence'])
        return log('sem_alteracao', "A IA sugeriu o CEP #{fmt(cep)} para o pedido #{@attempt.tiny_order_id}, mas com confiança abaixo do mínimo configurado.", decision:, payload:)
      end
      unless decision['action'] == 'corrigir' && chosen && confirmed?(cep)
        return log('sem_alteracao', "A IA não corrigiu o endereço do pedido #{@attempt.tiny_order_id}.", decision:, payload:)
      end

      apply(chosen, decision, payload)
    rescue OpenAi::Failure => e
      log('falhou', e.message)
    end

    private

    def place = [@address['cidade'].presence, @address['uf'].presence].compact.join('/')

    def apply(row, decision, payload)
      correction = AddressCorrection.find_or_initialize_by(tiny_order_id: @attempt.tiny_order_id.to_s)
      return log('sem_alteracao', 'Já existe uma correção de CEP feita por alguém: a IA não mexe.') if correction.cep.present?

      new_values = { 'cep' => row['cep'].to_s.gsub(/\D/, ''), 'bairro' => row['bairro'].presence, 'cidade' => row['localidade'].presence,
                     'uf' => row['uf'].presence }.compact
      changes = new_values.filter_map do |field, value|
        before = @address[field]
        next if plain(before) == plain(value)
        next if correction[field].present? # o que alguém já corrigiu à mão fica

        correction[field] = value
        { campo: field, antes: before.presence, depois: value }
      end
      correction.save!
      log('aplicada', "Pedido #{@attempt.tiny_order_id}: CEP #{fmt(@address['cep'])} → #{fmt(new_values['cep'])} " \
                      "(#{[row['logradouro'], row['complemento'].presence, row['bairro']].compact_blank.join(', ')}). " \
                      'A próxima rodada da criação no Correios usa o endereço novo.',
          decision:, payload:, changes:, record: correction)
    end

    # O CEP existe mesmo (consulta direta) e é da mesma cidade e UF do pedido.
    def confirmed?(cep)
      via = get("#{VIACEP}/#{cep}/json/")
      via.is_a?(Hash) && via['erro'].blank? && plain(via['uf']) == plain(@address['uf']) &&
        plain(via['localidade']) == plain(@address['cidade'])
    end

    # Todos os CEPs da rua na cidade do pedido (busca por endereço do ViaCEP).
    def street_candidates
      street = @address['endereco'].to_s.sub(/\s*,.*\z/, '').sub(/\s+\d+\s*\z/, '').sub(AddressDataFixer::STREET_TYPES, '').strip
      uf = @address['uf'].to_s.upcase
      city = @address['cidade'].to_s
      return [] if street.size < 3 || uf.size != 2 || city.size < 3

      url = "#{VIACEP}/#{ERB::Util.url_encode(uf)}/#{ERB::Util.url_encode(city)}/#{ERB::Util.url_encode(street)}/json/"
      rows = Array(get(url)).select { |r| r.is_a?(Hash) && r['cep'].present? }
      rows.map { |r| r.slice('cep', 'logradouro', 'complemento', 'bairro', 'localidade', 'uf', 'unidade') }.first(40)
    end

    def user_prompt(candidates)
      <<~TXT
        O Correios recusou criar o pedido #{@attempt.tiny_order_id} da loja online.
        Motivo encontrado pelo Honey: #{@attempt.message}

        Endereço que o cliente digitou:
        #{JSON.pretty_generate(@address)}

        CEPs que existem para essa rua em #{place} (ViaCEP, base dos Correios):
        #{JSON.pretty_generate(candidates)}

        Escolha o CEP certo para este endereço, ou responda "nao_corrigir" se nenhum é seguro.
      TXT
    end

    def system_prompt
      <<~PROMPT
        Você corrige endereços de entrega de pedidos que o Correios recusou, no Honey (sistema da Chase Brasil).
        Siga as regras; elas valem mais do que seu conhecimento geral.

        #{Knowledge.for(:endereco)}

        Como decidir:
        - Só escolha um CEP da lista de candidatos, copiando o valor exatamente.
        - O CEP tem que ser da mesma rua. Quando a rua tem faixas (complemento "até 281 - lado ímpar",
          "de 282 ao fim - lado par"), o número da casa tem que estar na faixa e no lado certo (par/ímpar).
        - Prefira o candidato do mesmo bairro que o cliente digitou. Se ainda houver dúvida entre CEPs, "nao_corrigir".
        - action: "corrigir" ou "nao_corrigir". cep: o CEP escolhido (ou vazio). confidence: 0 a 1.
        - reason: uma ou duas frases em português (qual faixa/bairro decidiu).
      PROMPT
    end

    def log(status, summary, decision: nil, payload: nil, changes: nil, record: nil)
      AiFix.log!(kind: 'endereco', status:, subject: @subject, record:, source: 'ia', model: OpenAi.model, summary:,
                 reasoning: decision&.dig('reason'), confidence: decision&.dig('confidence'), field_changes: changes, payload:)
    end

    def plain(text) = I18n.transliterate(text.to_s).downcase.squish

    def fmt(cep) = cep.to_s.gsub(/\D/, '').sub(/\A(\d{5})(\d{3})\z/, '\1-\2')

    def get(url)
      response = HTTParty.get(url, timeout: TIMEOUT, headers: { 'Accept' => 'application/json' })
      response.success? ? JSON.parse(response.body) : nil
    rescue StandardError => e
      Rails.logger.warn("[Ai::AddressFixer] #{url}: #{e.message}")
      nil
    end

    SCHEMA = {
      type: 'object', additionalProperties: false, required: %w[action cep confidence reason],
      properties: {
        action: { type: 'string', enum: %w[corrigir nao_corrigir] }, cep: { type: 'string' },
        confidence: { type: 'number' }, reason: { type: 'string' }
      }
    }.freeze
  end
end
