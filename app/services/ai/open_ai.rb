module Ai
  # Chamada à OpenAI com resposta em JSON validada por um schema (Structured Outputs).
  # A chave é a mesma do agente do WhatsApp (OPENAI_API_KEY); o modelo se escolhe na tela do agente.
  class OpenAi
    class Failure < StandardError; end

    ENDPOINT = 'https://api.openai.com/v1/chat/completions'.freeze

    def self.configured? = ENV['OPENAI_API_KEY'].present?
    # Modelo do Agente de Completude (rotinas de correção); cada agente escolhe o seu em Agentes › Configuração.
    def self.model = AiAgentConfig.model_for('completude')

    # Modelos de raciocínio (o1, o3, o4-mini, gpt-5, gpt-6...) só aceitam a temperature padrão.
    def self.tuned(body, temperature)
      body[:temperature] = temperature unless body[:model].to_s.match?(/\A(o\d|gpt-[5-9])/)
      body
    end

    # schema: JSON Schema estrito da resposta (todas as propriedades em required, additionalProperties false).
    # Devolve o Hash já parseado.
    def self.json(system:, user:, schema:, name:, timeout: 120, temperature: 0, model: nil)
      raise Failure, 'A chave da OpenAI (OPENAI_API_KEY) não está configurada no servidor.' unless configured?

      body = tuned({
        model: model || self.model,
        messages: [{ role: 'system', content: system }, { role: 'user', content: user }],
        response_format: { type: 'json_schema', json_schema: { name: name, strict: true, schema: schema } }
      }, temperature)
      response = Faraday.new(request: { timeout: timeout, open_timeout: 10 }).post(ENDPOINT) do |req|
        req.headers['Authorization'] = "Bearer #{ENV.fetch('OPENAI_API_KEY')}"
        req.headers['Content-Type'] = 'application/json'
        req.body = body.to_json
      end
      unless response.success?
        detail = (JSON.parse(response.body).dig('error', 'message') rescue nil)
        raise Failure, "OpenAI respondeu #{response.status}#{": #{detail.to_s.truncate(160)}" if detail}"
      end

      message = JSON.parse(response.body).dig('choices', 0, 'message') || {}
      raise Failure, "A OpenAI recusou: #{message['refusal'].to_s.truncate(160)}" if message['refusal'].present?

      JSON.parse(message['content'].to_s)
    rescue Faraday::Error => e
      raise Failure, "Sem comunicação com a OpenAI (#{e.class.name.demodulize})."
    rescue JSON::ParserError
      raise Failure, 'A OpenAI devolveu uma resposta que não é JSON.'
    end

    # Conversa com ferramentas (function calling): devolve a mensagem da IA ({'content', 'tool_calls'}).
    def self.chat(messages:, tools: nil, timeout: 120, temperature: 0.2, model: nil)
      raise Failure, 'A chave da OpenAI (OPENAI_API_KEY) não está configurada no servidor.' unless configured?

      body = tuned({ model: model || self.model, messages: messages }, temperature)
      body[:tools] = tools if tools.present?
      complete(body, timeout:)
    end

    # Manda um corpo no formato do chat/completions (model, messages, tools, tool_choice, response_format) e devolve
    # a mensagem da IA no mesmo formato ({'content', 'tool_calls'}). Os modelos de raciocínio (GPT-5/6, o-series)
    # não aceitam ferramentas no chat/completions ("Function tools with reasoning_effort are not supported"): com
    # ferramentas, a conversa vai pelo /v1/responses e volta convertida.
    def self.complete(body, timeout: 120)
      body = body.deep_symbolize_keys
      return Responses.call(body, timeout:) if body[:tools].present? && reasoning_model?(body[:model])

      response = post(ENDPOINT, body, timeout:)
      JSON.parse(response.body).dig('choices', 0, 'message') || {}
    rescue JSON::ParserError
      raise Failure, 'A OpenAI devolveu uma resposta que não é JSON.'
    end

    def self.reasoning_model?(model) = model.to_s.match?(/\A(o\d|gpt-[5-9])/)

    def self.post(url, body, timeout: 120)
      response = Faraday.new(request: { timeout: timeout, open_timeout: 10 }).post(url) do |req|
        req.headers['Authorization'] = "Bearer #{ENV.fetch('OPENAI_API_KEY')}"
        req.headers['Content-Type'] = 'application/json'
        req.body = body.to_json
      end
      unless response.success?
        detail = (JSON.parse(response.body).dig('error', 'message') rescue nil)
        raise Failure, "OpenAI respondeu #{response.status}#{": #{detail.to_s.truncate(160)}" if detail}"
      end
      response
    rescue Faraday::Error => e
      raise Failure, "Sem comunicação com a OpenAI (#{e.class.name.demodulize})."
    end

    # Ponte chat/completions -> /v1/responses: converte mensagens, ferramentas e resposta.
    module Responses
      ENDPOINT = 'https://api.openai.com/v1/responses'.freeze

      module_function

      def call(body, timeout: 120)
        request = { model: body[:model], input: input(body[:messages]), store: false }
        request[:tools] = body[:tools].map { |t| tool(t) }
        request[:tool_choice] = body[:tool_choice] if body[:tool_choice].is_a?(String)
        request[:text] = { format: { type: 'json_object' } } if body.dig(:response_format, :type).to_s == 'json_object'
        message(JSON.parse(OpenAi.post(ENDPOINT, request, timeout:).body))
      rescue JSON::ParserError
        raise Failure, 'A OpenAI devolveu uma resposta que não é JSON.'
      end

      def input(messages)
        Array(messages).flat_map do |m|
          m = m.to_h.deep_symbolize_keys
          case m[:role].to_s
          when 'tool'
            [{ type: 'function_call_output', call_id: m[:tool_call_id].to_s, output: m[:content].to_s }]
          when 'assistant'
            text = m[:content].present? ? [{ role: 'assistant', content: m[:content].to_s }] : []
            text + Array(m[:tool_calls]).map do |c|
              { type: 'function_call', call_id: c[:id].to_s, name: c.dig(:function, :name).to_s,
                arguments: c.dig(:function, :arguments).to_s }
            end
          else
            [{ role: m[:role].to_s, content: m[:content].to_s }]
          end
        end
      end

      # As ferramentas do Honey não seguem o modo estrito (nem todo parâmetro é obrigatório): strict false.
      def tool(definition)
        fn = definition[:function] || definition
        { type: 'function', name: fn[:name], description: fn[:description], parameters: fn[:parameters],
          strict: fn[:strict] || false }.compact
      end

      def message(data)
        output = Array(data['output'])
        refusal = output.flat_map { |o| Array(o['content']) }.find { |c| c['type'] == 'refusal' }
        raise Failure, "A OpenAI recusou: #{refusal['refusal'].to_s.truncate(160)}" if refusal

        text = output.select { |o| o['type'] == 'message' }.flat_map { |o| Array(o['content']) }
                     .select { |c| c['type'] == 'output_text' }.map { |c| c['text'] }.join
        calls = output.select { |o| o['type'] == 'function_call' }.map do |o|
          { 'id' => o['call_id'], 'type' => 'function', 'function' => { 'name' => o['name'], 'arguments' => o['arguments'].to_s } }
        end
        { 'role' => 'assistant', 'content' => text.presence, 'tool_calls' => calls.presence }.compact
      end
    end
  end
end
