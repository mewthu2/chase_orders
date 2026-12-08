require 'test_helper'

class AiAgentScreensTest < ActionDispatch::IntegrationTest
  def setup
    AiRule.import_docs!
    @admin = User.create!(name: 'Admin Agente', email: 'admin_agente@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    @product = Product.create!(sku: 'SOH-1780-P', shopify_product_name: 'Soho T-shirt', ncm: '61143000')
    @fix = AiFix.create!(kind: 'ncm', status: 'aplicada', subject: 'SOH-1780', record: @product, source: 'ia', confidence: 0.8,
                         summary: 'NCM 6114.30.00 gravado em 1 SKU do modelo SOH-1780 (SOH-1780-P).', reasoning: 'Peça de malha.',
                         field_changes: [{ sku: 'SOH-1780-P', campo: 'ncm', antes: nil, depois: '61143000' }])
  end

  test 'só admin cuida do agente: quem não é admin não vê, não cria regra e não avalia' do
    user = User.create!(name: 'Sem', email: 'sem_agente@example.com', password: 'password123')
    user.profiles << Profile.create!(name: 'Sem agente')
    sign_in user

    get ai_agent_path
    assert_redirected_to root_path
    get agents_path
    assert_redirected_to root_path
    patch ai_agent_path, params: { ai_agent_setting: { enabled: '0' } }
    assert AiAgentSetting.current.enabled
    assert_no_difference -> { AiRule.count } do
      post ai_rules_path, params: { ai_rule: { title: 'X', body: 'Y', area_list: ['geral'] } }
    end
    rule = AiRule.first
    delete ai_rule_path(rule)
    assert AiRule.exists?(rule.id)
    post feedback_ai_fix_path(@fix), params: { verdict: 'errado', note: 'x' }
    assert_nil @fix.reload.feedback
  end

  test 'tela do agente mostra configurações e as regras iniciais e salva a configuração' do
    sign_in @admin

    get ai_agent_path
    assert_response :success
    assert_select 'h3', text: /Regras do agente/
    assert_select '.ai-rule summary b', text: 'NCMs usados no catálogo da Chase'
    assert_select '.ai-rule summary b', text: 'O que a IA nunca altera'

    patch ai_agent_path, params: { ai_agent_setting: { enabled: '1', ncm_enabled: '0', address_enabled: '1', note_enabled: '1', min_confidence: '70', model: 'gpt-4.1-mini', instructions: 'Micro Chip é poliamida.' } }
    assert_redirected_to ai_agent_path
    setting = AiAgentSetting.current
    assert_equal [false, 0.7, 'gpt-4.1-mini', 'Micro Chip é poliamida.'], [setting.ncm_enabled, setting.min_confidence.to_f, setting.model, setting.instructions]
  end

  test 'cria, desliga e exclui regra' do
    sign_in @admin

    post ai_rules_path, params: { ai_rule: { title: 'Saias', body: 'Saia é `61045300`.', area_list: %w[ncm nota_fiscal] } }
    rule = AiRule.last
    assert_equal %w[Saias equipe ncm,nota_fiscal], [rule.title, rule.source, rule.areas]
    assert_equal @admin, rule.user

    patch ai_rule_path(rule), params: { ai_rule: { active: false } }
    assert_not rule.reload.active
    assert_equal 'ncm,nota_fiscal', rule.areas

    delete ai_rule_path(rule)
    assert_not AiRule.exists?(rule.id)
  end

  test 'lista de correções e avaliação "Errado" ensinam o agente' do
    sign_in @admin

    get ai_fixes_path
    assert_response :success
    assert_select 'td', text: /SOH-1780/

    post feedback_ai_fix_path(@fix), params: { verdict: 'errado', correct_value: '61099000', note: 'Soho é camiseta: 61099000.' }
    assert_redirected_to ai_fixes_path
    assert_equal '61099000', @product.reload.ncm
    assert_equal 'errado', @fix.reload.feedback
    assert AiRule.exists?(source: 'aprendido', ai_fix_id: @fix.id)

    get ai_agent_path
    assert_select '.ai-rule.is-learned summary b', text: /SOH-1780/
  end

  test 'trocar o NCM em Dados fiscais ensina o agente' do
    sign_in @admin

    patch fiscal_product_path(@product), params: { product: { ncm: '61099000' } }

    assert_equal 'errado', @fix.reload.feedback
    assert_match(/trocou à mão/, AiRule.last.body)
  end

  test 'Agente em ação mostra o pedido parado por NCM, o CEP e a nota rejeitada' do
    user = User.create!(name: 'Vendedor', email: 'vend_agente@example.com', password: 'password123')
    order = B2bOrder.new(kind: :sale, user: user, client: Client.create!(responsible_name: 'Fulano', business_name: 'Loja Fit Ltda'),
                         correios_order_id: 999, status: :preparando_envio)
    order.b2b_order_items.build(sku: 'TAI-1783-P', name: 'Tailor', quantity: 1, price: 10, discount: 0)
    order.save!(validate: false)
    Product.create!(sku: 'TAI-1783-P', shopify_product_name: 'Tailor Ballet')
    Attempt.create!(kinds: :send_xml_honey, b2b_order_id: order.id, status: :error, error: 'NF-e não autorizada: Dados fiscais ausentes: NCM do SKU TAI-1783-P.')
    Attempt.create!(kinds: :create_correios_order, tiny_order_id: 920_976_743, status: :error,
                    message: 'CEP 83540-000 não existe nos Correios (Rio Branco do Sul/PR). Corrija o endereço.')
    AiFix.create!(kind: 'endereco', status: 'sem_alteracao', subject: 'Pedido Tiny 920976743', summary: 'A IA não corrigiu o endereço.')
    sign_in @admin

    get ai_radar_path

    assert_response :success
    assert_select '.ai-case.is-aguardando .ai-case-title', text: /Atacado ##{order.id} · Loja Fit Ltda/
    assert_select '.ai-case.is-precisa .ai-case-title', text: /Pedido do site 920976743/
    assert_select '.ai-timeline li', minimum: 2
  end

  test 'o histórico do Em ação é paginado' do
    10.times { |i| AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: "Caso #{i}", summary: "Resumo #{i}") }
    sign_in @admin

    get ai_radar_path
    assert_select '.ai-timeline li', count: AiRadarsController::FEED_PER_PAGE
    assert_select '.ai-timeline li b', text: 'Caso 9'
    assert_select '.ai-feed-pages', text: /Mostrando 1–8 de 11/
    assert_select ".ai-feed-pages a[href*='page=2'][href$='#historico']"

    get ai_radar_path(page: 2)
    assert_select '.ai-timeline li', count: 3
    assert_select '.ai-timeline li b', text: 'SOH-1780'
  end

  test 'ADM › Agentes lista o Agente de Completude de Pedidos e leva às abas dele' do
    sign_in @admin

    get root_path
    assert_select "a[href='#{agents_path}']", text: /Agentes/

    get agents_path
    assert_response :success
    assert_select '.ai-agent-card b', text: 'Agente de Completude de Pedidos - Ajustes logísticos e fiscais'
    assert_select ".ai-agent-card a[href='#{ai_radar_path}']"
    assert_select ".ai-agent-card a[href='#{ai_agent_path}']"

    [ai_radar_path, ai_agent_path, ai_fixes_path].each do |path|
      get path
      assert_response :success
      assert_select 'h1', text: /Agente de Completude de Pedidos - Ajustes logísticos e fiscais/
      assert_select ".ai-tab.is-active[href='#{path}']"
    end
  end

  test 'sino no topo assina o WebSocket, lista os avisos e abrir marca como lido' do
    AiFix.create!(kind: 'nota_fiscal', status: 'falhou', subject: 'NF-e 10/1', summary: 'OpenAI fora do ar.')
    sign_in @admin

    get root_path
    assert_select '.ai-bell turbo-cable-stream-source'
    assert_select '#aiAlertCount', text: '1'
    assert_select '#aiAlertList .ai-alert-item.is-unread', text: /NF-e 10\/1/

    post read_ai_alerts_path
    assert_response :no_content
    assert_equal 0, AiAlert.unread_count_for(@admin)
  end

  test 'quem não recebe avisos não vê o sino; a configuração escolhe quem recebe' do
    user = User.create!(name: 'Comum', email: 'comum_sino@example.com', password: 'password123')
    user.profiles << Profile.create!(name: 'Comum sino', screen_keys: ['stock_corrections'])
    sign_in user
    get stock_corrections_path
    assert_select '.ai-bell', count: 0

    sign_in @admin
    patch ai_agent_path, params: { ai_agent_setting: { enabled: '1', alert_user_ids: ['', user.id.to_s] } }
    assert_equal [user.id], AiAgentSetting.current.alert_user_ids

    sign_in user
    get stock_corrections_path
    assert_select '.ai-bell'
  end

  test 'caso não resolvido mostra Sugerir correção e o envio aplica' do
    product = Product.create!(sku: 'LEG-9-P', shopify_product_name: 'Legging')
    fix = AiFix.create!(kind: 'ncm', status: 'sem_alteracao', subject: 'LEG-9', summary: 'Sem NCM seguro.')
    sign_in @admin

    get ai_fixes_path(st: 'sem_alteracao')
    assert_select "script#ai-suggest-#{fix.id}"

    post suggest_ai_fix_path(fix), params: { ncm: '61046300', note: 'Legging é 61046300.' }
    assert_redirected_to ai_fixes_path
    assert_equal '61046300', product.reload.ncm
  end

  test 'Em ação mostra as etapas do pedido corrigido e a conversa com o cliente' do
    support = Whatsapp::Connection.create!(name: 'Suporte CHASE', provider: 'evolution', phone: '+551151964815', state: 'connected', enabled: true)
    fix = AiFix.create!(kind: 'endereco', status: 'aplicada', source: 'cliente', subject: 'Pedido Tiny 920963834', summary: 'Cliente confirmou.')
    Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 920963834)
    wa = Whatsapp::Contact.resolve!(support, { 'remoteJid' => '554899991234@s.whatsapp.net' })
    conversation = support.conversations.create!(contact: wa)
    msg = conversation.messages.create!(connection: support, direction: 'outgoing', body: 'Oi, Mariana! Pode confirmar o endereço?', state: 'sent', sent_at: 1.hour.ago, by_agent: true)
    AiCustomerContact.create!(tiny_order_id: '920963834', ai_fix: fix, status: 'resolvido', phone: '+5548999991234', customer_name: 'Mariana',
                              conversation: conversation, message: msg, sent_at: msg.sent_at, order_number: '#5120')
    sign_in @admin

    get ai_radar_path
    assert_response :success
    assert_select '.ai-follow li.is-done', text: /Pedido criado no Correios/
    assert_select '.ai-follow li.is-now', text: /Nota emitida/
    assert_select '.ai-wa-msg.is-out', text: /Pode confirmar o endereço/
    assert_select "a.ai-wa-open[href*='c=#{conversation.id}']"
  end
end

