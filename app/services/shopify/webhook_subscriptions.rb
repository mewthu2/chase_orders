# frozen_string_literal: true

module Shopify
  # Optional, explicit provisioning for this app's shop-scoped subscriptions.
  # Never invoked by boot, a deploy, a webhook, or the normal order import.
  class WebhookSubscriptions
    class Error < StandardError; end

    ENDPOINT = 'https://chasebrasil.myshopify.com/admin/api/2026-07/graphql.json'
    CALLBACK = 'https://honey.chasebrasil.com/webhooks/shopify'
    MAX_PAGES = 100

    LIST = <<~GRAPHQL
      query HoneyWebhookSubscriptions($after: String) {
        webhookSubscriptions(first: 100, after: $after) {
          nodes { id topic uri format filter includeFields }
          pageInfo { hasNextPage endCursor }
        }
      }
    GRAPHQL
    CREATE = <<~GRAPHQL
      mutation HoneyWebhookSubscriptionCreate($topic: WebhookSubscriptionTopic!, $input: WebhookSubscriptionInput!) {
        webhookSubscriptionCreate(topic: $topic, webhookSubscription: $input) {
          webhookSubscription { id }
          userErrors { field message }
        }
      }
    GRAPHQL
    READ = <<~GRAPHQL
      query HoneyWebhookSubscriptionRead($id: ID!) {
        webhookSubscription(id: $id) { id topic uri format filter includeFields }
      }
    GRAPHQL

    def call(apply: false)
      raise ArgumentError, 'apply deve ser true ou false.' unless [true, false].include?(apply)
      if apply && (ENV['SHOPIFY_WEBHOOKS_ENABLED'] != 'true' || ENV['SHOPIFY_WEBHOOK_SECRET'].blank?)
        raise Error, 'Ative SHOPIFY_WEBHOOKS_ENABLED e configure SHOPIFY_WEBHOOK_SECRET antes de aplicar.'
      end

      @token = ENV['CHASE_ORDERS_TOKEN'].presence
      raise Error, 'CHASE_ORDERS_TOKEN não configurado.' unless @token

      subscriptions = list_subscriptions
      report = { dry_run: !apply, existing: [], missing: [], conflicts: [], created: [], blocked: false }
      ShopifyWebhookEvent::TOPICS.each do |topic|
        rows = subscriptions.select { |row| row['topic'] == graphql_topic(topic) }
        if rows.empty?
          report[:missing] << topic
        elsif rows.all? { |row| compatible?(row, topic) }
          report[:existing] << topic
        else
          report[:conflicts] << topic
        end
      end
      return report unless apply

      # Do not start a partial configuration when another callback or a restricted
      # payload already exists for one of these topics. Review it manually.
      if report[:conflicts].any?
        report[:blocked] = true
        return report
      end

      report[:missing].each do |topic|
        create_and_verify!(topic)
        report[:created] << topic
      end
      report[:missing] -= report[:created]
      report
    ensure
      @token = nil
    end

    private

    def graphql_topic(topic) = topic.tr('/', '_').upcase

    def list_subscriptions
      rows = []
      cursor = nil
      seen_cursors = []
      MAX_PAGES.times do
        connection = execute(LIST, after: cursor).fetch('webhookSubscriptions')
        nodes = connection.fetch('nodes')
        raise Error, 'Listagem de assinaturas incompleta. Nenhuma alteração iniciada.' unless nodes.is_a?(Array)
        nodes.each { |node| validate_node!(node) }
        rows.concat(nodes)
        page = connection.fetch('pageInfo')
        has_next = page.fetch('hasNextPage')
        raise Error, 'Paginação de assinaturas inválida.' unless [true, false].include?(has_next)
        return rows unless has_next

        cursor = page.fetch('endCursor')
        unless cursor.is_a?(String) && cursor.present? && !seen_cursors.include?(cursor)
          raise Error, 'Paginação de assinaturas incompleta. Nenhuma alteração iniciada.'
        end
        seen_cursors << cursor
      end
      raise Error, 'Limite da listagem de assinaturas atingido. Nenhuma alteração iniciada.'
    rescue KeyError, NoMethodError, TypeError
      raise Error, 'Resposta de assinaturas incompleta. Nenhuma alteração iniciada.', cause: nil
    end

    def validate_node!(node)
      valid = node.is_a?(Hash) && node['id'].is_a?(String) &&
        node['id'].match?(%r{\Agid://shopify/WebhookSubscription/[1-9]\d*\z}) &&
        %w[topic uri format].all? { |key| node[key].is_a?(String) && node[key].present? } &&
        node.key?('filter') && (node['filter'].nil? || node['filter'].is_a?(String)) &&
        node['includeFields'].is_a?(Array) && node['includeFields'].all? { |field| field.is_a?(String) }
      raise Error, 'Resposta de assinatura inválida.' unless valid
      node
    end

    def compatible?(node, topic)
      node['topic'] == graphql_topic(topic) && node['uri'] == CALLBACK &&
        node['format'] == 'JSON' && node['filter'].blank? && node['includeFields'].empty?
    end

    def create_and_verify!(topic)
      result = execute(CREATE, topic: graphql_topic(topic), input: { uri: CALLBACK, format: 'JSON' })
        .fetch('webhookSubscriptionCreate')
      errors = result.fetch('userErrors')
      unless errors.is_a?(Array) && errors.empty?
        # Shopify messages may echo callback URLs or other app configuration.
        raise Error, "A Shopify recusou a assinatura de #{topic}. Confira as permissões e a configuração do app; execute a simulação antes de repetir."
      end
      id = result.fetch('webhookSubscription').fetch('id')
      unless id.is_a?(String) && id.match?(%r{\Agid://shopify/WebhookSubscription/[1-9]\d*\z})
        raise Error, "Criação de #{topic} sem confirmação. Execute a simulação antes de repetir."
      end
      saved = validate_node!(execute(READ, id: id).fetch('webhookSubscription'))
      unless saved['id'] == id && compatible?(saved, topic)
        raise Error, "Leitura de confirmação divergente para #{topic}. Execute a simulação antes de repetir."
      end
    rescue KeyError, NoMethodError, TypeError
      raise Error, "Resposta incompleta para #{topic}. Execute a simulação antes de repetir.", cause: nil
    end

    def execute(query, variables)
      response = HTTParty.post(ENDPOINT,
        headers: { 'X-Shopify-Access-Token' => @token, 'Content-Type' => 'application/json' },
        body: { query: query, variables: variables }.to_json, timeout: 15, follow_redirects: false)
      raise Error, 'Consulta Shopify não confirmada. Execute a simulação antes de repetir.' unless response.success?

      body = response.parsed_response
      unless body.is_a?(Hash) && body['errors'].blank? && body['data'].is_a?(Hash)
        raise Error, 'Resposta Shopify não confirmada. Confira o acesso do app e execute a simulação antes de repetir.'
      end
      body['data']
    rescue JSON::ParserError, Timeout::Error, SocketError, IOError, SystemCallError, OpenSSL::SSL::SSLError, HTTParty::Error
      raise Error, 'Conexão Shopify não confirmada. Execute a simulação antes de repetir.', cause: nil
    end
  end
end
