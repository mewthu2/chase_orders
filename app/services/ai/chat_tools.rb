module Ai
  # Ferramentas de consulta do chat com o agente (function calling): a IA pede os dados de um pedido, cliente,
  # pedido de atacado ou produto e o Honey busca na hora, no próprio banco, no Tiny, na Shopify e no Correios Log.
  # Tudo só leitura. Cada resultado volta em JSON (limitado), e um erro de uma fonte não derruba as outras.
  class ChatTools
    MAX_JSON = 14_000
    TINY_TOKEN = 'TOKEN_TINY3_PRODUCTION'.freeze
    SHOP = 'chasebrasil.myshopify.com'.freeze

    DEFINITIONS = [
      { name: 'consultar_pedido_site',
        description: 'Tudo de um pedido do site (Shopify/Tiny): histórico no Honey (criação no Correios, nota, XML, rastreio, ' \
                     'correções de endereço, ações do agente, conversa com o cliente), o pedido no Tiny (cliente, endereço, ' \
                     'itens, nota), o pedido na Shopify (pagamento, envio, cliente, itens) e o pedido no Correios Log.',
        parameters: { type: 'object', additionalProperties: false, required: %w[referencia],
                      properties: { referencia: { type: 'string', description: 'Número do pedido na Shopify (#5120), id do Tiny (921083189), número do pedido no Tiny ou id do Correios (25514418).' } } } },
      { name: 'consultar_cliente',
        description: 'Clientes do site cadastrados no Honey (vindos da Shopify) por nome, e-mail, telefone ou CPF, com os pedidos de cada um.',
        parameters: { type: 'object', additionalProperties: false, required: %w[termo],
                      properties: { termo: { type: 'string', description: 'Nome, e-mail, telefone ou CPF.' } } } },
      { name: 'consultar_pedido_atacado',
        description: 'Pedido de atacado, abastecimento ou transferência do Honey (B2B): cliente, situação, itens, notas, envio ao Correios e tentativas.',
        parameters: { type: 'object', additionalProperties: false, required: %w[numero],
                      properties: { numero: { type: 'string', description: 'Número do pedido de atacado no Honey (ex.: 166).' } } } },
      { name: 'consultar_produto',
        description: 'Produto pelo SKU: cadastro no Honey (nome, NCM, preço) e o saldo no estoque do Correios Log (o armazém).',
        parameters: { type: 'object', additionalProperties: false, required: %w[sku],
                      properties: { sku: { type: 'string', description: 'SKU, ex.: TAI-1435-P.' } } } },
      { name: 'obter_xml_nota',
        description: 'Baixa o XML da nota fiscal de um pedido e anexa o arquivo à sua resposta (a pessoa baixa pelo botão do anexo). ' \
                     'Atacado/abastecimento/transferência do Honey: o XML autorizado (nfeProc) guardado no Honey. Pedido do site: o XML da nota no Tiny.',
        parameters: { type: 'object', additionalProperties: false, required: %w[tipo referencia],
                      properties: { tipo: { type: 'string', enum: %w[atacado site], description: 'atacado (pedido B2B do Honey) ou site (Shopify/Tiny).' },
                                    referencia: { type: 'string', description: 'Atacado: número do pedido no Honey (ex.: 189). Site: número da Shopify (#5120), id do Tiny ou id do Correios.' } } } }
    ].freeze

    SHOPIFY_QUERY = <<~GRAPHQL.freeze
      query ChatOrder($query: String!) {
        orders(first: 1, query: $query) {
          nodes {
            legacyResourceId name createdAt cancelledAt cancelReason closedAt
            displayFinancialStatus displayFulfillmentStatus tags note email phone
            paymentGatewayNames discountCodes
            totalPriceSet { shopMoney { amount } }
            totalDiscountsSet { shopMoney { amount } }
            totalShippingPriceSet { shopMoney { amount } }
            customer { legacyResourceId displayName email phone numberOfOrders }
            shippingAddress { name address1 address2 city provinceCode zip phone }
            billingAddress { name address1 address2 city provinceCode zip phone }
            customAttributes { key value }
            shippingLines(first: 5) { nodes { title } }
            fulfillments { status createdAt trackingInfo { number company url } }
            lineItems(first: 60) { nodes { sku name quantity currentQuantity originalUnitPriceSet { shopMoney { amount } } } }
          }
        }
      }
    GRAPHQL

    def self.openai_tools = DEFINITIONS.map { |d| { type: 'function', function: d } }

    # Arquivos montados pelas ferramentas ({ io:, filename:, content_type: }), anexados à resposta (Ai::Chat#take_files).
    def files = (@files ||= [])

    # Executa a ferramenta pedida pela IA e devolve o JSON do resultado.
    def call(name, args)
      result = case name
               when 'consultar_pedido_site' then site_order(args['referencia'])
               when 'consultar_cliente' then customers(args['termo'])
               when 'consultar_pedido_atacado' then b2b_order(args['numero'])
               when 'consultar_produto' then product(args['sku'])
               when 'obter_xml_nota' then invoice_xml(args['tipo'], args['referencia'])
               else { erro: "Ferramenta desconhecida: #{name}" }
               end
      json = result.to_json
      json.size > MAX_JSON ? "#{json.first(MAX_JSON)}… (cortado)" : json
    rescue StandardError => e
      { erro: "#{e.class.name.demodulize}: #{e.message.truncate(200)}" }.to_json
    end

    # ---- pedido do site ----

    def site_order(reference)
      ref = reference.to_s.strip
      digits = ref.gsub(/\D/, '')
      return { erro: 'Informe o número do pedido.' } if digits.empty?

      tiny_order_id, shopify = resolve_site_order(digits)
      tiny = tiny_order_id ? safely { Tiny::Orders.obtain_order(ENV.fetch(TINY_TOKEN), tiny_order_id)&.dig(:pedido) } : nil
      shopify ||= tiny.is_a?(Hash) && tiny[:numero_ecommerce].present? ? shopify_order("name:##{tiny[:numero_ecommerce].to_s.delete('#')}") : nil
      return { erro: "Não achei o pedido #{ref} no Honey, no Tiny nem na Shopify." } if tiny_order_id.nil? && shopify.nil?

      { referencia: ref, id_tiny: tiny_order_id,
        honey: tiny_order_id ? honey_site(tiny_order_id) : nil,
        tiny: tiny.is_a?(Hash) ? tiny_summary(tiny) : tiny,
        nota_fiscal_tiny: tiny.is_a?(Hash) && tiny[:id_nota_fiscal].to_i.positive? ? tiny_invoice(tiny[:id_nota_fiscal]) : nil,
        shopify: shopify && shopify_summary(shopify),
        correios_log: correios_order(tiny_order_id) }.compact
    end

    # Id do pedido no Tiny a partir do id do Tiny (9 dígitos), do Correios (8, começa com 2), do número da Shopify ou
    # do número no Tiny. Devolve [id_tiny, pedido_da_shopify (quando precisou buscar lá)].
    def resolve_site_order(digits)
      shopify = nil
      tiny_order_id = if digits.size == 9 then digits.to_i
                      elsif digits.size == 8 && digits.start_with?('2')
                        Attempt.where(order_correios_id: digits.to_i).where.not(tiny_order_id: nil).pick(:tiny_order_id)
                      end
      if tiny_order_id.nil?
        shopify = shopify_order("name:##{digits}")
        tiny_order_id = Order.where(shopify_order_id: shopify['legacyResourceId'].to_s).pick(:tiny_order_id) if shopify
        tiny_order_id ||= tiny_search(numeroEcommerce: digits) || tiny_search(numero: digits)
      end
      [tiny_order_id, shopify]
    end

    def honey_site(tiny_order_id)
      attempts = Attempt.where(tiny_order_id:).order(:id).last(40)
      correios_ids = attempts.filter_map(&:order_correios_id).uniq
      order = Order.find_by(tiny_order_id:)
      { tentativas: attempts.map { |a| attempt_row(a) },
        ids_no_correios: correios_ids,
        correcao_de_endereco: AddressCorrection.for(tiny_order_id)&.attributes&.slice('cep', 'endereco', 'numero', 'complemento', 'bairro', 'cidade', 'uf', 'awaiting_tiny_fix_message')&.compact_blank,
        acoes_do_agente: AiFix.where('subject LIKE ?', "%#{tiny_order_id}%").order(:id).last(10).map { |f| { quando: time(f.created_at), situacao: AiFix::STATUSES.dig(f.status, 0), resumo: f.summary.to_s.truncate(400) } },
        conversa_com_o_cliente: contact(tiny_order_id),
        pedido_no_honey: order && { loja: order.try(:location)&.try(:name), vendedor: order.staff_name, tags: order.tags, total: order.current_total_price&.to_f,
                                    descontos: order.current_total_discounts&.to_f, cupons: order.discount_codes, criado_na_shopify: time(order.shopify_creation_date) }.compact }.compact
    end

    def attempt_row(a)
      { quando: time(a.created_at), etapa: a.kinds, situacao: a.status, id_correios: a.order_correios_id, nota: a.id_nota_fiscal,
        rastreio: a.tracking.presence, mensagem: (a.message.presence || a.error).to_s.truncate(240).presence }.compact
    end

    def contact(tiny_order_id)
      c = AiCustomerContact.find_by(tiny_order_id: tiny_order_id.to_s)
      return nil unless c

      { situacao: c.label, cliente: c.customer_name, telefone: c.phone, pedido: c.order_number, etapa: c.follow_stage,
        mensagens: c.conversation ? c.conversation.messages.order(:id).last(8).map { |m| "#{m.direction == 'incoming' ? 'cliente' : 'suporte'}: #{(m.body.presence || m.try(:preview)).to_s.truncate(200)}" } : nil }.compact
    end

    def tiny_summary(p)
      address = ->(h) { h.is_a?(Hash) ? h.to_h.symbolize_keys.slice(:nome, :nome_destinatario, :cpf_cnpj, :endereco, :numero, :complemento, :bairro, :cep, :cidade, :uf, :fone, :email).compact_blank : nil }
      items = Array(p[:itens]).map { |i| (i[:item] || i).to_h.symbolize_keys.slice(:codigo, :descricao, :quantidade, :valor_unitario) }
      { numero: p[:numero], numero_ecommerce: p[:numero_ecommerce], data: p[:data_pedido], situacao: p[:situacao],
        cliente: address.call(p[:cliente]), endereco_entrega: address.call(p[:endereco_entrega]), itens: items,
        frete: p[:valor_frete], total: p[:total_pedido], forma_envio: p[:forma_envio], forma_frete: p[:forma_frete],
        marcadores: Array(p[:marcadores]).map { |m| (m[:marcador] || m).try(:[], :descricao) }.compact.presence,
        observacoes: p[:obs].to_s.truncate(300).presence, id_nota_fiscal: p[:id_nota_fiscal].presence }.compact
    end

    def tiny_invoice(id)
      n = safely { Tiny::Invoices.obtain_invoice(id, ENV.fetch(TINY_TOKEN)) }
      return n unless n.is_a?(Hash)

      { id:, numero: n[:numero], serie: n[:serie], situacao: n[:descricao_situacao], chave: n[:chave_acesso].presence,
        destinatario: n[:cliente].is_a?(Hash) ? n[:cliente].to_h.symbolize_keys.slice(:nome, :endereco, :numero, :bairro, :cep, :cidade, :uf).compact_blank : nil }.compact
    end

    def tiny_search(**query)
      body = safely { JSON.parse(HTTParty.get(ENV.fetch('PEDIDOS_PESQUISA'), query: { token: ENV.fetch(TINY_TOKEN), formato: 'json', **query }, timeout: 15)) }
      return nil unless body.is_a?(Hash)

      body.dig('retorno', 'pedidos', 0, 'pedido', 'id')&.to_i
    end

    def shopify_order(query)
      session = ShopifyAPI::Auth::Session.new(shop: SHOP, access_token: ENV.fetch('CHASE_ORDERS_TOKEN'))
      response = ShopifyAPI::Clients::Graphql::Admin.new(session:).query(query: SHOPIFY_QUERY, variables: { query: })
      response.body.dig('data', 'orders', 'nodes', 0)
    rescue StandardError => e
      Rails.logger.warn("[Ai::ChatTools] Shopify #{query}: #{e.message}")
      nil
    end

    def shopify_summary(n)
      money = ->(h) { h&.dig('shopMoney', 'amount')&.to_f }
      { numero: n['name'], id: n['legacyResourceId'], criado: n['createdAt'], cancelado: n['cancelledAt'], motivo_cancelamento: n['cancelReason'],
        pagamento: n['displayFinancialStatus'], envio: n['displayFulfillmentStatus'], formas_de_pagamento: n['paymentGatewayNames'],
        total: money.call(n['totalPriceSet']), descontos: money.call(n['totalDiscountsSet']), frete: money.call(n['totalShippingPriceSet']),
        cupons: n['discountCodes'].presence, tags: n['tags'].presence, observacao: n['note'].to_s.truncate(300).presence,
        cliente: n['customer'] && { nome: n.dig('customer', 'displayName'), email: n.dig('customer', 'email'), telefone: n.dig('customer', 'phone'), pedidos: n.dig('customer', 'numberOfOrders') }.compact,
        email: n['email'], telefone: n['phone'], endereco_entrega: n['shippingAddress'], endereco_cobranca: n['billingAddress'],
        atributos: Array(n['customAttributes']).to_h { |a| [a['key'], a['value']] }.presence,
        modo_de_envio: Array(n.dig('shippingLines', 'nodes')).map { |l| l['title'] }.presence,
        entregas: Array(n['fulfillments']).map { |f| { situacao: f['status'], em: f['createdAt'], rastreio: Array(f['trackingInfo']).map { |t| [t['company'], t['number']].compact.join(' ') } } }.presence,
        itens: Array(n.dig('lineItems', 'nodes')).map { |i| { sku: i['sku'], nome: i['name'], quantidade: i['currentQuantity'] || i['quantity'], preco: money.call(i['originalUnitPriceSet']) } } }.compact
    end

    def correios_order(tiny_order_id)
      return nil unless tiny_order_id

      id = Attempt.where(tiny_order_id:).where.not(order_correios_id: nil).order(:id).pick(:order_correios_id)
      return nil unless id

      response = safely { Correios::Orders.get_tracking(id) }
      body = response.respond_to?(:parsed_response) ? response.parsed_response : response
      { id_correios: id, dados: body.is_a?(String) ? body.truncate(1_500) : body }
    end

    # ---- cliente ----

    def customers(term)
      t = term.to_s.strip
      return { erro: 'Informe nome, e-mail, telefone ou CPF.' } if t.size < 3

      digits = t.gsub(/\D/, '')
      like = "%#{Customer.sanitize_sql_like(t)}%"
      scope = Customer.where('name LIKE :q OR email LIKE :q', q: like)
      scope = scope.or(Customer.where('phone LIKE :d OR default_address_phone LIKE :d', d: "%#{digits.last(8)}%")) if digits.size >= 8
      list = scope.limit(5).to_a
      return { erro: "Nenhum cliente com \"#{t}\" no Honey." } if list.empty?

      list.map do |c|
        { nome: c.name, email: c.email, telefone: c.phone.presence || c.default_address_phone, pedidos_na_shopify: c.orders_count,
          total_gasto: c.total_spent&.to_f, tags: c.tags.presence, desde: time(c.shopify_created_at),
          endereco: [c.default_address_address1, c.default_address_address2, c.default_address_city, c.default_address_province, c.default_address_zip].compact_blank.join(', ').presence,
          ultimos_pedidos_no_honey: Order.where(customer_id: c.id).order(id: :desc).limit(8).map { |o| { id_tiny: o.tiny_order_id, shopify_id: o.shopify_order_id, total: o.current_total_price&.to_f, em: time(o.shopify_creation_date) }.compact } }.compact
      end
    end

    # ---- atacado ----

    def b2b_order(number)
      order = B2bOrder.find_by(id: number.to_s.gsub(/\D/, ''))
      return { erro: "Pedido de atacado ##{number} não existe no Honey." } unless order

      { numero: order.id, tipo: order.kind, situacao: order.status, criado: time(order.created_at),
        cliente: order.client && { nome: order.client.try(:business_name).presence || order.client.try(:responsible_name), cnpj: order.client.try(:cnpj) }.compact,
        destino: order.transfer_location&.name, id_correios: order.correios_order_id, xml_enviado: time(order.xml_sent_at), rastreio: order.tracking_code.presence,
        tiny: [order.tiny_reference_number, order.tiny_reference_id].compact.presence,
        itens: order.b2b_order_items.limit(80).map { |i| { sku: i.try(:sku), quantidade: i.try(:quantity), preco: i.try(:price)&.to_f }.compact },
        notas: order.fiscal_notes.map { |n| { numero: n.number, serie: n.series, situacao: n.status, sefaz: n.sefaz_message.to_s.truncate(160).presence }.compact },
        tentativas: Attempt.where(b2b_order_id: order.id).order(:id).last(25).map { |a| attempt_row(a) } }.compact
    end

    # ---- XML da nota ----

    def invoice_xml(kind, reference)
      digits = reference.to_s.gsub(/\D/, '')
      return { erro: 'Informe o número do pedido.' } if digits.empty?

      kind.to_s == 'atacado' ? b2b_invoice_xml(digits) : site_invoice_xml(digits)
    end

    # Notas do Honey com XML (a autorizada primeiro; sem ela, a mais recente) e, nos pedidos antigos emitidos pelo
    # Tiny, o XML que a rotina guardou na tentativa de envio ao Correios.
    def b2b_invoice_xml(number)
      order = B2bOrder.find_by(id: number)
      return { erro: "Pedido de atacado ##{number} não existe no Honey." } unless order

      notes = order.fiscal_notes.select(&:xml_available?)
      note = notes.select(&:autorizada?).max_by(&:id) || notes.max_by(&:id)
      if note
        return attach_xml(note.xml.download, "NFe#{note.access_key.presence || note.number}.xml",
                          nota: note.number, serie: note.series, situacao: note.status_label, chave: note.access_key.presence)
      end

      xml = Attempt.where(b2b_order_id: order.id).where.not(xml_nota: [nil, '']).order(:id).last&.xml_nota
      return attach_xml(xml, "NFe-atacado-#{order.id}.xml", origem: 'XML guardado no envio ao Correios') if xml

      { erro: "O pedido de atacado ##{order.id} não tem nota com XML no Honey (notas: #{order.fiscal_notes.map { |n| "#{n.number} #{n.status}" }.join(', ').presence || 'nenhuma'})." }
    end

    def site_invoice_xml(digits)
      tiny_order_id, = resolve_site_order(digits)
      return { erro: "Não achei o pedido #{digits} no Honey, no Tiny nem na Shopify." } unless tiny_order_id

      invoice_id = Attempt.where(tiny_order_id:).where.not(id_nota_fiscal: [nil, 0]).order(:id).last&.id_nota_fiscal
      invoice_id ||= Tiny::Orders.obtain_order(ENV.fetch(TINY_TOKEN), tiny_order_id)&.dig(:pedido, :id_nota_fiscal).to_i.nonzero?
      return { erro: "O pedido #{tiny_order_id} ainda não tem nota fiscal no Tiny." } unless invoice_id

      body = Tiny::Invoices.obtain_xml(invoice_id, ENV.fetch(TINY_TOKEN)).body.to_s
      xml = Nokogiri::XML(body).at_xpath('//*[local-name()="xml_nfe"]')&.inner_html.to_s.strip
      if xml.empty?
        error = body[%r{<erro>(.*?)</erro>}m, 1].to_s.strip
        return { erro: "O Tiny não devolveu o XML da nota #{invoice_id}#{": #{error.truncate(200)}" if error.present?}." }
      end

      key = xml[/Id="NFe(\d{44})"/, 1]
      attach_xml(xml, "NFe#{key || invoice_id}.xml", id_tiny: tiny_order_id, id_nota_tiny: invoice_id, chave: key)
    end

    def attach_xml(content, filename, **info)
      files << { io: StringIO.new(content.to_s), filename:, content_type: 'application/xml' }
      { ok: true, arquivo: filename, **info.compact,
        aviso: 'O XML vai anexado à sua resposta, com botão para baixar. Não escreva link nem caminho.' }
    end

    # ---- produto ----

    def product(sku)
      sku = sku.to_s.strip.upcase
      p = Product.find_by(sku:)
      stock = safely { Correios::Orders.get_stock(sku, timeout: 15) }
      stock = stock.parsed_response if stock.respond_to?(:parsed_response)
      { sku:, honey: p ? { nome: p.shopify_product_name, ncm: p.ncm.presence, preco: p.price, custo: p.cost }.compact : 'não cadastrado no Honey',
        estoque_correios_log: stock.is_a?(String) ? stock.truncate(800) : stock }
    end

    private

    def time(value) = value && I18n.l(value.in_time_zone, format: '%d/%m/%Y %H:%M')

    def safely
      yield
    rescue StandardError => e
      { erro: "#{e.class.name.demodulize}: #{e.message.truncate(200)}" }
    end
  end
end
