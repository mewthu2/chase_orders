module Whatsapp
  class MessagesController < BaseController
    before_action :require_attendance
    before_action :set_conversation
    def index
      scope = @conversation.messages.includes(:user, :media) # autor e anexo de cada mensagem
      if params[:after_id].present?
        fresh = scope.where('id > ?', params[:after_id].to_i).order(:id).limit(100).to_a
        known = scope.where(id: Array(params[:ids]).first(200)).to_a
        rows = (fresh + known).uniq(&:id)
        render json: { messages: rows.map { |m| payload(m) }, after_id: fresh.last&.id || params[:after_id].to_i, more_new: fresh.length == 100 }
      else
        if params[:before].present?
          cursor = JSON.parse(Base64.urlsafe_decode64(params[:before].to_s))
          unless cursor.is_a?(Array) && cursor.length == 2 && cursor[0].is_a?(String) && cursor[1].is_a?(Integer) && cursor[1].positive?
            raise ArgumentError, 'Página de histórico inválida.'
          end
          time, id = cursor
          scope = scope.where('sent_at < ? OR (sent_at = ? AND id < ?)', Time.iso8601(time), Time.iso8601(time), id)
        end
        rows = scope.order(sent_at: :desc, id: :desc).limit(51).to_a
        page = rows.first(50)
        oldest = page.last
        render json: { messages: page.reverse.map { |m| payload(m) }, after_id: page.map(&:id).max || 0,
          before: rows.length > 50 ? Base64.urlsafe_encode64([oldest.sent_at.iso8601(6), oldest.id].to_json) : nil }
      end
    end

    def create
      nonce = params.require(:client_nonce).to_s
      raise ArgumentError, 'Identificador de envio inválido.' unless nonce.match?(/\A[a-zA-Z0-9-]{16,64}\z/)
      message = nil
      @conversation.connection.with_lock do
        message = @conversation.connection.messages.find_by(client_nonce: nonce)
        if message
          raise ArgumentError, 'Identificador usado em outra conversa.' unless message.conversation_id == @conversation.id
        else
          # A conversa pode ter sido finalizada enquanto o envio aguardava o bloqueio do número.
          @conversation.lock!
          if @conversation.auto_closed_at?
            raise ArgumentError, 'Atendimento finalizado após 24 horas. Clique em Reabrir antes de enviar.'
          end
          body = params[:body].to_s
          upload = params[:file]
          raise ArgumentError, 'Escreva uma mensagem ou selecione um arquivo.' if body.blank? && upload.blank?
          raise ArgumentError, 'A mensagem deve ter até 10.000 caracteres.' if body.length > 10_000
          raise ArgumentError, 'Este número precisa ser conectado antes do envio.' unless @conversation.connection.connected?
          if upload
            _, kind = Media.inspect_upload(upload.tempfile, filename: upload.original_filename)
            if kind == 'audio' && body.present?
              raise ArgumentError, 'Áudios não aceitam legenda. Envie o texto em uma mensagem separada.'
            end
          end
          message = @conversation.messages.create!(connection: @conversation.connection, user: current_user, client_nonce: nonce,
            body: body, direction: 'outgoing', state: 'queued', sent_at: Time.current)
          Media.store!(message, upload.tempfile, filename: upload.original_filename) if upload
          @conversation.update!(last_message_at: message.sent_at, last_message_preview: message.preview.truncate(180))
          # Resposta aprovada do agente segue com ele ligado; resposta escrita pela equipe pausa o agente na conversa.
          from_draft = params[:from_draft] == '1' && @conversation.agent_draft_for_id.present?
          finish = from_draft && @conversation.agent_draft_finish?
          @conversation.team_replied!(pause_agent: !from_draft)
          @conversation.update!(state: 'closed') if finish
        end
      end
      SendJob.perform_later(message.id) if message.state == 'queued'
      render json: payload(message), status: :accepted
    end

    def retry_send
      message = @conversation.messages.find(params[:id])
      @conversation.connection.with_lock do
        message.reload
        raise ArgumentError, 'Somente uma falha confirmada antes do envio pode ser repetida.' unless message.state == 'failed'
        message.update!(state: 'queued', error_code: nil)
      end
      SendJob.perform_later(message.id)
      render json: payload(message), status: :accepted
    end

    # Editar o texto de uma mensagem própria (o WhatsApp só aceita até 15 minutos depois).
    def update
      message = @conversation.messages.find(params[:id])
      text = params.require(:body).to_s
      raise ArgumentError, 'Escreva o novo texto da mensagem.' if text.strip.empty?
      raise ArgumentError, 'A mensagem deve ter até 10.000 caracteres.' if text.length > 10_000
      unless message.editable_by?(current_user)
        raise ArgumentError, 'Só dá para editar suas mensagens de texto até 15 minutos depois do envio.'
      end
      if text != message.body
        @conversation.connection.gateway.edit_message(message, text)
        message.update!(body: text, edited_at: Time.current)
        refresh_preview(message)
      end
      render json: payload(message)
    rescue Providers::Evolution::Error
      render json: { error: 'O WhatsApp não confirmou a edição. A mensagem continua como estava; tente de novo.' }, status: :unprocessable_entity
    end

    # Apagar para todos uma mensagem própria.
    def destroy
      message = @conversation.messages.find(params[:id])
      unless message.deletable_by?(current_user)
        raise ArgumentError, 'Só dá para apagar suas próprias mensagens enviadas, até 2 dias depois do envio.'
      end
      @conversation.connection.gateway.delete_message(message)
      message.update!(deleted_at: Time.current)
      refresh_preview(message)
      render json: payload(message)
    rescue Providers::Evolution::Error
      render json: { error: 'O WhatsApp não confirmou a exclusão. A mensagem continua para o cliente; tente de novo.' }, status: :unprocessable_entity
    end

    def attachment
      message = @conversation.messages.find(params[:id])
      raise ActiveRecord::RecordNotFound if message.deleted?
      media = message.media || raise(ActiveRecord::RecordNotFound)
      # Private route, authorized on every request. No blob IDs or remote URLs leave the server.
      # Tudo abre direto na conversa; o link "Baixar" usa ?download=1.
      data = media.download
      disposition = params[:download].present? ? 'attachment' : 'inline'
      response.headers['X-Content-Type-Options'] = 'nosniff'
      response.headers['Accept-Ranges'] = 'bytes'
      # Safari só toca vídeo/áudio quando o servidor responde a pedidos parciais (Range).
      if (range = request.headers['Range'].to_s.match(/\Abytes=(\d*)-(\d*)\z/)) && (range[1].present? || range[2].present?)
        total = data.bytesize
        first, last = if range[1].empty? then [[total - range[2].to_i, 0].max, total - 1]
                      else [range[1].to_i, range[2].present? ? [range[2].to_i, total - 1].min : total - 1] end
        if first > last || first >= total
          response.headers['Content-Range'] = "bytes */#{total}"
          return head(:range_not_satisfiable)
        end
        response.headers['Content-Range'] = "bytes #{first}-#{last}/#{total}"
        return send_data(data.byteslice(first..last), type: media.content_type, filename: media.filename,
          disposition: disposition, status: :partial_content)
      end
      send_data data, type: media.content_type, filename: media.filename, disposition: disposition
    end

    private
    def set_conversation = @conversation = authorized_conversations.find(params[:conversation_id])
    def payload(message)
      deleted = message.deleted?
      message.slice(:id, :body, :kind, :direction, :state, :sent_at, :media_state, :client_nonce).merge(
        author: message.author_name, sender: message.sender_name, by_agent: message.by_agent?,
        media_url: message.media && !deleted ? attachment_whatsapp_conversation_message_path(@conversation, message) : nil,
        filename: deleted ? nil : message.media&.filename,
        body: deleted ? nil : message.body, media_state: deleted ? nil : message.media_state,
        edited: message.edited?, deleted: deleted,
        can_edit: message.editable_by?(current_user), can_delete: message.deletable_by?(current_user))
    end

    # A lista de conversas mostra a última mensagem: acompanha a edição ou exclusão.
    def refresh_preview(message)
      last = @conversation.messages.order(sent_at: :desc, id: :desc).first
      @conversation.update!(last_message_preview: message.preview.truncate(180)) if last&.id == message.id
    end
  end
end
