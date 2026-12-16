require 'net/http'
require 'base64'

module Whatsapp
  module Providers
    # Contract pinned to Evolution API 2.3.7 (cd800f2976e1e5b682fbf86a01ee4d85ae61f370).
    # Never follow provider redirects or log response bodies, which can contain credentials.
    class Evolution
      class Error < StandardError; end
      class Unavailable < Error; end
      class Rejected < Error; end
      class NotConfigured < Error; end
      MAX_RESPONSE = 16.megabytes
      attr_reader :connection
      def initialize(connection) = @connection = connection

      def self.configured?
        %w[WHATSAPP_EVOLUTION_URL WHATSAPP_EVOLUTION_API_KEY WHATSAPP_WEBHOOK_BASE_URL].all? { |k| ENV[k].present? }
      end

      def ensure_instance
        existing = instances.find { |i| i['name'] == connection.instance_key }
        unless existing
          request(:post, '/instance/create', instanceName: connection.instance_key, integration: 'WHATSAPP-BAILEYS',
            qrcode: false, groupsIgnore: false, readMessages: false, readStatus: false, syncFullHistory: false,
            webhook: webhook_config)
        end
        request(:post, "/webhook/set/#{instance}", webhook: webhook_config)
        allow_groups
      end

      # Instâncias antigas foram criadas com groupsIgnore: liga o recebimento de grupos sem mexer no resto.
      def allow_groups
        current = request(:get, "/settings/find/#{instance}")
        current = {} unless current.is_a?(Hash)
        return false if current.key?('groupsIgnore') && current['groupsIgnore'] == false
        settings = { rejectCall: false, msgCall: '', groupsIgnore: false, alwaysOnline: false, readMessages: false,
          readStatus: false, syncFullHistory: false }
        settings.each_key { |k| settings[k] = current[k.to_s] if current.key?(k.to_s) && !current[k.to_s].nil? }
        request(:post, "/settings/set/#{instance}", settings.merge(groupsIgnore: false))
        true
      end

      # Todos os grupos em que o número está, direto do WhatsApp (a Evolution não guardou os ignorados).
      def groups
        Array(request(:get, "/group/fetchAllGroups/#{instance}?getParticipants=false")).select { |g| g.is_a?(Hash) }
      end

      def group_subject(jid)
        request(:get, "/group/findGroupInfos/#{instance}?groupJid=#{CGI.escape(jid)}")['subject'].to_s
      end
      def connect = request(:get, "/instance/connect/#{instance}")
      def reconnect
        state['state'] == 'close' ? connect : request(:post, "/instance/restart/#{instance}")
      end
      def disconnect = request(:delete, "/instance/logout/#{instance}")
      def delete_instance = request(:delete, "/instance/delete/#{instance}")
      def state
        status = request(:get, "/instance/connectionState/#{instance}").dig('instance', 'state')
        raise Unavailable, 'unexpected_provider_state' unless %w[open close connecting].include?(status)
        info = instances.find { |i| i['name'] == connection.instance_key } || {}
        { 'state' => status, 'wuid' => info['ownerJid'] }
      end
      def instances
        request(:get, "/instance/fetchInstances?instanceName=#{instance}")
      rescue Rejected => e
        raise unless e.message == 'provider_http_404'
        []
      end

      def send_message(message)
        target = message.conversation.contact.provider_jid
        raise Rejected, 'invalid_recipient' unless Phone.chat_jid?(target)
        if message.kind == 'text'
          # Mensagem do agente: mostra "digitando…" por alguns segundos antes, como uma pessoa.
          options = message.by_agent? ? { delay: rand(2_500..6_000) } : {}
          request(:post, "/message/sendText/#{instance}", number: target, text: message.body, linkPreview: false, **options)
        else
          media = message.media
          raise Rejected, 'missing_media' unless media
          encoded = Base64.strict_encode64(media.download)
          if message.kind == 'audio'
            request(:post, "/message/sendWhatsAppAudio/#{instance}", number: target, audio: encoded, encoding: true)
          else
            request(:post, "/message/sendMedia/#{instance}", number: target, mediatype: message.kind,
              mimetype: media.content_type, fileName: media.filename, caption: message.body.to_s, media: encoded)
          end
        end
      end

      # [{ 'exists' => true, 'jid' => '5548...@s.whatsapp.net', 'number' => '5548...' }]
      def check_numbers(numbers)
        Array(request(:post, "/chat/whatsappNumbers/#{instance}", numbers: numbers))
      end

      def media(message)
        request(:post, "/chat/getBase64FromMediaMessage/#{instance}", message: { key: message.provider_key }, convertToMp4: false)
      end

      def history(from:, to:, page: 1)
        request(:post, "/chat/findMessages/#{instance}", where: { messageTimestamp: { gte: from.iso8601, lte: to.iso8601 } }, page: page, offset: 100).fetch('messages')
      end

      def find_message(id)
        request(:post, "/chat/findMessages/#{instance}", where: { key: { id: id } }, page: 1, offset: 10).dig('messages', 'records') || []
      end

      # Editar/apagar usa a chave exatamente como a Evolution guardou (LID ou número).
      def edit_message(message, text)
        key = stored_key(message)
        request(:post, "/chat/updateMessage/#{instance}", number: key['remoteJid'], key: key, text: text)
      end

      def delete_message(message)
        key = stored_key(message)
        request(:delete, "/chat/deleteMessageForEveryone/#{instance}", id: key['id'], remoteJid: key['remoteJid'], fromMe: true)
      end

      # A conversa guardada na Evolution traz a chave original da última mensagem (LID + número).
      def chat(jid)
        request(:post, "/chat/findChats/#{instance}", where: { remoteJid: jid }).first
      end

      private

      def instance = connection.instance_key
      def stored_key(message)
        key = find_message(message.provider_id).first&.dig('key') || message.provider_key || {}
        key = { 'id' => key['id'], 'remoteJid' => key['remoteJid'], 'fromMe' => true }
        raise Rejected, 'message_not_found' unless key['id'] == message.provider_id && Phone.chat_jid?(key['remoteJid'])
        key
      end
      def webhook_config
        base = ENV.fetch('WHATSAPP_WEBHOOK_BASE_URL', '').delete_suffix('/')
        raise NotConfigured, 'provider_not_configured' if base.blank?
        { enabled: true, url: "#{base}/whatsapp/webhooks/#{instance}", byEvents: false, base64: false,
          headers: { 'X-Honey-Webhook-Token' => connection.webhook_token },
          events: Event::KINDS.map { |e| e.tr('.', '_').upcase } }
      end

      def request(method, path, body = nil)
        raise NotConfigured, 'provider_not_configured' unless self.class.configured?
        base = URI(ENV.fetch('WHATSAPP_EVOLUTION_URL').delete_suffix('/'))
        raise NotConfigured, 'invalid_provider_url' unless %w[http https].include?(base.scheme) && base.host && !base.userinfo && base.path.to_s.empty?
        uri = URI("#{base}#{path}")
        klass = { get: Net::HTTP::Get, post: Net::HTTP::Post, delete: Net::HTTP::Delete }.fetch(method)
        req = klass.new(uri)
        req['apikey'] = ENV.fetch('WHATSAPP_EVOLUTION_API_KEY')
        req['Content-Type'] = 'application/json'
        req.body = body.to_json if body
        response_body = +''
        code = nil
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 5, read_timeout: 35, write_timeout: 20, max_retries: 0) do |http|
          http.request(req) do |res|
            code = res.code.to_i
            res.read_body do |chunk|
              response_body << chunk
              raise Unavailable, 'provider_response_too_large' if response_body.bytesize > MAX_RESPONSE
            end
          end
        end
        raise Rejected, "provider_http_#{code}" if (400..499).cover?(code)
        raise Unavailable, "provider_http_#{code}" unless (200..299).cover?(code)
        parsed = JSON.parse(response_body.presence || '{}')
        raise Unavailable, 'provider_operation_failed' if parsed.is_a?(Hash) && parsed['error'] == true
        parsed
      rescue JSON::ParserError, IOError, SystemCallError, Timeout::Error, SocketError, OpenSSL::SSL::SSLError
        raise Unavailable, 'provider_unavailable'
      end
    end
  end
end
