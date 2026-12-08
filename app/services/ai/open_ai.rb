module Ai
  # Chamada à OpenAI com resposta em JSON validada por um schema (Structured Outputs).
  # A chave é a mesma do agente do WhatsApp (OPENAI_API_KEY); o modelo se escolhe na tela do agente.
  class OpenAi
    class Failure < StandardError; end

    ENDPOINT = 'https://api.openai.com/v1/chat/completions'.freeze

    def self.configured? = ENV['OPENAI_API_KEY'].present?
    def self.model = AiAgentSetting.current.model.presence || ENV['AI_DOCTOR_MODEL'].presence || 'gpt-4.1'

    # schema: JSON Schema estrito da resposta (todas as propriedades em required, additionalProperties false).
    # Devolve o Hash já parseado.
    def self.json(system:, user:, schema:, name:, timeout: 90, temperature: 0)
      raise Failure, 'A chave da OpenAI (OPENAI_API_KEY) não está configurada no servidor.' unless configured?

      body = {
        model: model, temperature: temperature,
        messages: [{ role: 'system', content: system }, { role: 'user', content: user }],
        response_format: { type: 'json_schema', json_schema: { name: name, strict: true, schema: schema } }
      }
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
    def self.chat(messages:, tools: nil, timeout: 60, temperature: 0.2)
      raise Failure, 'A chave da OpenAI (OPENAI_API_KEY) não está configurada no servidor.' unless configured?

      body = { model: model, temperature: temperature, messages: messages }
      body[:tools] = tools if tools.present?
      response = Faraday.new(request: { timeout: timeout, open_timeout: 10 }).post(ENDPOINT) do |req|
        req.headers['Authorization'] = "Bearer #{ENV.fetch('OPENAI_API_KEY')}"
        req.headers['Content-Type'] = 'application/json'
        req.body = body.to_json
      end
      unless response.success?
        detail = (JSON.parse(response.body).dig('error', 'message') rescue nil)
        raise Failure, "OpenAI respondeu #{response.status}#{": #{detail.to_s.truncate(160)}" if detail}"
      end

      JSON.parse(response.body).dig('choices', 0, 'message') || {}
    rescue Faraday::Error => e
      raise Failure, "Sem comunicação com a OpenAI (#{e.class.name.demodulize})."
    rescue JSON::ParserError
      raise Failure, 'A OpenAI devolveu uma resposta que não é JSON.'
    end
  end
end
