module Whatsapp
  class ConversationsController < BaseController
    before_action :require_attendance
    before_action -> { head :forbidden unless current_user.can?('whatsapp_attend', 'C') }, only: :create
    before_action -> { head :forbidden unless current_user.can?('whatsapp_attend', 'E') }, only: [:update, :bulk_close, :link_customer]
    def index
      @connections = authorized_connections.order(:name)
      respond_to do |format|
        format.html
        format.json do
          scope = authorized_conversations.with_message_cursor.preload(:connection, :contact, :assignee)
          scope = scope.where(connection_id: params[:connection_id]) if params[:connection_id].present?
          scope = scope.where(state: params[:state]) if %w[open closed].include?(params[:state])
          scope = scope.where(stage: params[:state]) if %w[pending responding].include?(params[:state])
          scope = scope.where(needs_human: true) if params[:human] == '1'
          scope = scope.where(assignee_id: current_user.id) if params[:mine] == '1'
          # Grupos ficam escondidos; o filtro "Grupos" mostra só eles.
          scope = params[:groups] == '1' ? scope.where(contact_id: Contact.groups.select(:id)) : scope.where.not(contact_id: Contact.groups.select(:id))
          if params[:q].present?
            q = ActiveRecord::Base.sanitize_sql_like(params[:q].to_s.truncate(100))
            scope = scope.joins(:contact).where('whatsapp_contacts.name LIKE :q OR whatsapp_contacts.phone LIKE :q', q: "%#{q}%")
          end
          if params[:unread] == '1'
            scope = scope.where(<<~SQL.squish, uid: current_user.id)
              EXISTS (SELECT 1 FROM whatsapp_messages m WHERE m.conversation_id = whatsapp_conversations.id
                AND m.direction = 'incoming' AND m.historical = 0 AND m.id > COALESCE(
                  (SELECT r.last_message_id FROM whatsapp_reads r WHERE r.conversation_id = whatsapp_conversations.id AND r.user_id = :uid), 0))
            SQL
          end
          page = params[:page].to_i.clamp(1, 1000)
          rows = scope.order(last_message_at: :desc, id: :desc).limit(51).offset((page - 1) * 50).to_a
          people = authorized_conversations.where.not(contact_id: Contact.groups.select(:id))
          pending = people.where(stage: 'pending').group(:connection_id).count
          human = people.where(needs_human: true, state: 'open').group(:connection_id).count
          render json: { conversations: rows.first(50).map { |c| summary(c).merge(close_version: c.close_version) }, more: rows.length > 50,
            connections: @connections.map { |c| c.slice(:id, :name, :phone, :state).merge(connected: c.connected?, pending_count: pending[c.id].to_i, human_count: human[c.id].to_i) } }
        end
      end
    end

    def show
      conversation = authorized_conversations.find(params[:id])
      render json: details(conversation)
    end

    def create
      connection = authorized_connections.find(params.require(:connection_id))
      phone = Phone.normalize(params.require(:phone))
      raise ArgumentError, 'Informe o telefone com DDI e DDD.' unless phone
      connection.with_lock do
        contact = Contact.resolve!(connection, { 'remoteJid' => "#{phone.delete_prefix('+')}@s.whatsapp.net" })
        conversation = connection.conversations.find_or_create_by!(contact: contact)
        render json: summary(conversation), status: :created
      end
    end

    def update
      conversation = authorized_conversations.find(params[:id])
      conversation.with_lock do
        action = params.require(:operation)
        case action
        when 'take'
          if conversation.assignee_id && conversation.assignee_id != current_user.id
            return render json: { error: 'Esta conversa já está com outra pessoa. Use Transferir.' }, status: :conflict
          end
          conversation.assignee = current_user
        when 'transfer'
          target = User.active.find(params.require(:assignee_id))
          raise ArgumentError, 'Essa pessoa não tem acesso a este número.' unless Connection.visible_to(target).where(id: conversation.connection_id).exists?
          conversation.assignee = target
        when 'close'
          next if conversation.state == 'closed'
          conversation.state = 'closed'
        when 'reopen'
          next unless conversation.state == 'closed'
          conversation.state = 'open'
        when 'pause_agent' then conversation.agent_paused = true
        when 'resume_agent' then conversation.assign_attributes(agent_paused: false)
        when 'discard_draft'
          conversation.clear_agent_draft
          conversation.agent_note = 'Sugestão descartada. Use "Pedir sugestão" para outra.'
        when 'resolve_human' then conversation.assign_attributes(needs_human: false, agent_note: nil)
        when 'ask_agent'
          # Pedido manual vale também para conversas que vieram do histórico importado.
          raise ArgumentError, 'O agente não responde em grupos.' if conversation.contact.group?
          last = conversation.messages.order(sent_at: :desc, id: :desc).first
          raise ArgumentError, 'O agente só sugere resposta quando a última mensagem é do cliente.' unless last&.direction == 'incoming'
          raise ArgumentError, 'Nenhuma automação ligada neste número. Ligue uma em Automações.' unless Automation.active_for(conversation.connection_id)
          conversation.agent_note = AgentJob::THINKING
          AgentJob.perform_later(conversation.id, last.id, true, current_user.id)
        else raise ArgumentError, 'Ação inválida.'
        end
        save_operation!(conversation, action)
      end
      render json: details(conversation)
    end

    def bulk_close
      connection_id, versions = bulk_selection
      raise ArgumentError, 'Seleção de conversas inválida.' unless versions

      connection = authorized_connections.find_by(id: connection_id)
      return render json: { closed_ids: [] } unless connection

      # Mesma ordem de bloqueio da entrada de mensagens e do agente: número, depois conversa.
      closed_ids = connection.with_lock do
        Conversation.uncached do
          user = User.find(current_user.id)
          next [] unless user.can?('whatsapp_attend', 'E')

          conversations = Conversation.visible_to(user).where(connection_id: connection.id, id: versions.keys, state: 'open')
            .with_message_cursor.preload(:connection, :contact, :assignee).order(:id).lock
          conversations.filter_map do |conversation|
            next unless conversation.close_version == versions.fetch(conversation.id)

            conversation.state = 'closed'
            save_operation!(conversation, 'close')
            conversation.id
          end
        end
      end
      render json: { closed_ids: closed_ids }
    end

    def read
      conversation = authorized_conversations.find(params[:id])
      conversation.mark_read!(current_user, params.require(:last_message_id))
      head :no_content
    end

    def shopify_context
      return head :forbidden unless ShopifyContext.allowed?(current_user)
      conversation = authorized_conversations.find(params[:id])
      contact = conversation.contact
      return head :not_found if contact.group?
      after = params[:coupon_after].presence
      return head :bad_request if after && !(after.is_a?(String) && after.bytesize <= 1024)

      version = contact.cache_key_with_version
      result = ShopifyContext.new(contact).call(coupon_after: after, include_exchanges: true,
                                               use_confirmation: true, include_martz: true)
      # Não entregue o resultado de uma consulta lenta depois de troca de vínculo ou de acesso.
      ActiveRecord::Base.uncached do
        user = User.find(current_user.id)
        return head :forbidden unless ShopifyContext.allowed?(user) && user.can_access_screen?('whatsapp_attend')
        fresh = Conversation.visible_to(user).find(conversation.id).contact
        return head :conflict if fresh.group? || fresh.cache_key_with_version != version
        if result[:identity_confirmed] && !Shopify::CustomerIdentity.same?(fresh.customer&.shopify_customer_id, contact.confirmed_shopify_customer_id)
          return head :conflict
        end
        if result[:state] == :matched && fresh.customer
          result[:customer] = customer_payload(fresh.customer)
          result[:orders_url] = orders_path(customer_id: fresh.customer_id)
        end
        render json: result.merge(contact_version: version)
      end
    end

    def link_customer
      return head :forbidden unless current_user.can_access_screen?('customers')
      confirm = params[:identity_confirmed] == true
      return head :forbidden if confirm && !ShopifyContext.allowed?(current_user)
      raise ArgumentError, 'Cadastro inválido.' if params[:customer_id].present? && !params[:customer_id].to_s.match?(/\A[1-9]\d*\z/)
      conversation = authorized_conversations.find(params[:id])
      conversation.with_lock do
        contact = conversation.contact.lock!
        raise ArgumentError, 'Grupo não se vincula a um cliente.' if contact.group?
        if contact.customer_id.to_s != params[:expected_customer_id].to_s ||
           ((confirm || params[:contact_version]) && params[:contact_version] != contact.cache_key_with_version)
          return render json: { error: 'O vínculo mudou. Confira a conversa novamente.' }, status: :conflict
        end
        customer = Customer.lock.find(params[:customer_id]) if params[:customer_id].present?
        if confirm
          raise ArgumentError, 'Selecione um cadastro Shopify válido.' unless ShopifyContext.customer_gid(customer&.shopify_customer_id)
          if params[:expected_shopify_id] != customer.shopify_customer_id
            return render json: { error: 'O cadastro mudou. Busque a cliente novamente.' }, status: :conflict
          end
        end
        conversation.change_customer!(customer, user: current_user, confirm_identity: confirm)
      end
      render json: details(conversation)
    end

    def customers
      return head :forbidden unless current_user.can_access_screen?('customers')
      conversation = authorized_conversations.find(params[:id])
      return head :not_found if conversation.contact.group?
      q = (params[:customer_query] || params[:q]).to_s.strip.truncate(80)
      if params.key?(:cpf)
        return head :forbidden unless ShopifyContext.allowed?(current_user)
        cpf = request.request_parameters['cpf']
        unless request.post? && cpf.is_a?(String) && CustomerByCpf.valid?(cpf)
          raise ArgumentError, 'Informe um CPF válido com 11 dígitos.'
        end
        matches = CustomerByCpf.call(cpf).order(:id).limit(20)
      elsif q.present?
        term = "%#{ActiveRecord::Base.sanitize_sql_like(q)}%"
        ids = Shopify::CustomerIdentity.forms(q)
        matches = Customer.where('name LIKE :q OR first_name LIKE :q OR last_name LIKE :q OR phone LIKE :q OR email = :exact OR shopify_customer_id IN (:ids)',
                                 q: term, exact: q.strip, ids: ids.presence || [q.strip]).limit(20)
      else
        # MySQL 8 normalization handles formatting without changing the customer registry.
        candidates = Phone.checkout_numbers(conversation.contact.phone).flat_map { |n| n.start_with?('55') ? [n, n[2..]] : [n] }
        matches = Customer.where("REGEXP_REPLACE(phone, '[^0-9]', '') IN (?)", candidates).limit(20)
      end
      render json: { customers: matches.map { |c| customer_payload(c) } }
    end

    private
    def save_operation!(conversation, action)
      conversation.save!
      conversation.activities.create!(user: current_user, action: action, assignee: conversation.assignee)
    end

    def bulk_selection
      return unless request.media_type == 'application/json'
      # O Rails remove valores null de arrays em params. Valide o lote original por inteiro.
      body = JSON.parse(request.raw_post)
      return unless body.is_a?(Hash) && body.size == 2 && valid_record_id?(body['connection_id'])
      items = body['conversations']
      return unless items.is_a?(Array) && items.size.between?(1, Conversation::BULK_CLOSE_LIMIT)

      versions = {}
      items.each do |item|
        return unless item.is_a?(Hash) && item.size == 2 && valid_record_id?(item['id']) && !versions.key?(item['id'])
        return unless item['version'].is_a?(String) && item['version'].present?
        versions[item['id']] = item['version']
      end
      [body['connection_id'], versions]
    end

    def valid_record_id?(value)
      value.is_a?(Integer) && value.between?(1, 2**63 - 1)
    end

    def summary(c)
      c.slice(:id, :state, :stage, :auto_closed_at, :needs_human, :agent_paused, :last_message_at, :last_message_preview, :assignee_id).merge(
        stage_label: c.contact.group? ? 'Grupo' : c.stage_label, has_draft: !c.agent_draft.nil?, group: c.contact.group?,
        name: c.contact.display_name, phone: c.contact.phone, connection_id: c.connection_id,
        connection_name: c.connection.name, connection_phone: c.connection.phone, connection_state: c.connection.state,
        assignee_name: c.assignee&.name, unread_count: c.unread_count(current_user))
    end
    def details(c)
      people = User.active.order(:name).select { |u| Connection.visible_to(u).where(id: c.connection_id).exists? }
      result = summary(c).merge(assignees: people.map { |u| u.slice(:id, :name) },
        can_link_customer: current_user.can?('whatsapp_attend', 'E') && current_user.can_access_screen?('customers') && !c.contact.group?,
        can_view_shopify: ShopifyContext.allowed?(current_user) && !c.contact.group?,
        contact_version: c.contact.cache_key_with_version,
        agent_note: c.agent_note, agent_draft: c.agent_draft, agent_draft_finish: c.agent_draft_finish,
        agent_paused_until: c.agent_paused_until, automation: automation_payload(c))
      if (result[:can_link_customer] || result[:can_view_shopify]) && c.contact.customer_id
        # Nome, telefone e link de pedidos só depois da conferência da identidade.
        result[:customer] = { id: c.contact.customer_id }
      end
      result
    end
    def automation_payload(c)
      return if c.contact.group? # agente e modo conversa não valem em grupo
      automation = Automation.active_for(c.connection_id)
      return unless automation
      { id: automation.id, name: automation.name, mode: automation.mode, mode_label: automation.mode_label,
        conversation_mode_minutes: automation.conversation_mode_minutes,
        url: (whatsapp_automation_path(automation) if Connection.administrable_by?(current_user)),
        open_gaps: automation.gaps.open.where(conversation_id: c.id).count }
    end
    def customer_payload(customer)
      { id: customer.id, name: customer.full_name.presence || customer.name, phone: customer.phone,
        shopify_id: customer.shopify_customer_id }
    end
  end
end
