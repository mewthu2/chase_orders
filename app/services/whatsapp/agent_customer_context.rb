# frozen_string_literal: true

module Whatsapp
  # Só para atendimento real. O modelo não recebe nem determina os IDs do vínculo.
  class AgentCustomerContext
    REVIEW = 'Confira a identidade da cliente e o vínculo com a Shopify em Visão geral antes de responder.'
    attr_reader :review, :used

    def initialize(conversation, automation, graphql: nil, requested_by_id: nil)
      @conversation = conversation
      @automation = automation
      @requested_by_id = requested_by_id
      @responsible_id = requested_by_id || conversation.assignee_id || automation.created_by_id
      @version = conversation.contact.cache_key_with_version
      @context = ShopifyContext.new(conversation.contact, graphql: graphql)
    end

    def authorized?(conversation)
      return false if conversation.contact.group? || conversation.connection_id != @automation.connection_id
      return false unless Automation.active_for(conversation.connection_id)&.id == @automation.id
      return false unless @automation.capabilities.exists?(key: 'order_lookup', enabled: true)

      return false unless (@requested_by_id || conversation.assignee_id || @automation.created_by_id) == @responsible_id
      user = responsible
      ShopifyContext.allowed?(user) && Connection.visible_to(user).exists?(conversation.connection_id)
    end

    def lookup(email, number: nil, overview: false)
      @used = true
      return hold unless authorized?(@conversation)
      @proof ||= evidence(@conversation)
      return hold unless @proof[:emails] == [email] && @proof[:numbers].size <= 1

      if @context.resolve == :conflict
        @replacement = @context.correction_for(email, @proof[:numbers])
        return hold unless @replacement

        return { aviso: 'Correção de vínculo em verificação. Não informe dados privados nesta resposta.' }
      end
      return hold unless @context.resolve == :matched
      orders = @context.verified_orders(email)
      return hold if orders.empty?
      if @proof[:numbers].any? && orders.none? { |o| o['name'].to_s.delete_prefix('#') == @proof[:numbers].first }
        return hold
      end

      if number.present?
        digits = number.to_s.delete_prefix('#')
        orders = orders.select { |o| o['name'].to_s.delete_prefix('#') == digits }
      end
      result = { encontrado: orders.any?, pedidos: orders.first(5).map { |o| @context.summary(o) } }
      return result unless overview

      @overview ||= @context.call
      # Não repasse ao modelo segredos de recuperação ou de resgate.
      carts = @overview.fetch(:carts)
      coupons = @overview.fetch(:coupons)
      @review = true if carts[:state] || coupons[:state] || (coupons[:next] && coupons[:items].empty?)
      result[:carrinhos] = carts[:items]&.first(3)&.map { |c| c.except(:link) } || { indisponivel: true }
      result[:cupons] = coupons[:items]&.first(3)&.map { |c| c.except(:codigo, :resumo) } || { indisponivel: true }
      result[:consulta_parcial] = true if coupons[:next]
      result
    rescue StandardError => e
      Rails.logger.warn("Whatsapp::AgentCustomerContext #{e.class}")
      hold
    end

    # Dentro do bloqueio do AgentJob, após revalidar a última mensagem, antes
    # de salvar uma sugestão ou enfileirar envio. Nunca sobrescreva uma troca manual.
    def apply!(conversation, decision)
      contact = conversation.contact.lock!
      if review || !authorized?(conversation) || contact.cache_key_with_version != @version ||
         evidence(conversation) != @proof
        request_review(decision)
      elsif @replacement
        target = Shopify::CustomerIdentity.unique_local(@replacement.shopify_customer_id, scope: Customer.lock)
        return request_review(decision) unless target && target.id == @replacement.id

        conversation.change_customer!(target, user: responsible, agent: true)
        decision.action = 'unsure'
        decision.question = 'Vínculo Shopify corrigido pelo agente após conferir telefone, e-mail e pedido. Revise o atendimento.'
        decision.reply = nil
      end
    end

    private

    def responsible
      User.find_by(id: @responsible_id)
    end

    # Não use texto da loja, histórico importado, mensagens apagadas nem argumentos
    # do modelo como comprovação. Pare também se a conversa cita identidades distintas.
    def evidence(conversation)
      texts = conversation.messages.where(direction: 'incoming', historical: false, deleted_at: nil)
                          .where(sent_at: 24.hours.ago..).order(sent_at: :desc, id: :desc)
                          .limit(Agent::HISTORY).pluck(:body).compact.join("\n").downcase
      { emails: texts.scan(/[\w.%+-]+@[\w.-]+\.[a-z]{2,}/).uniq,
        numbers: texts.scan(/(?:#|\bpedido\s*(?:n[º°o.]?\s*)?#?)\s*(\d{3,15})\b/).flatten.uniq }
    end

    def hold
      @review = true
      { erro: REVIEW }
    end

    def request_review(decision)
      decision.action = 'unsure'
      decision.question = REVIEW
      decision.reply = nil
    end
  end
end
