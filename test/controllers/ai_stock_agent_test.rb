require 'test_helper'

class AiStockAgentTest < ActionDispatch::IntegrationTest
  def setup
    AiRule.import_docs!
    @admin = User.create!(name: 'Admin Estoque', email: 'admin_estoque@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
  end

  test 'só admin vê Em ação e Parâmetros do agente de estoque' do
    user = User.create!(name: 'Sem', email: 'sem_estoque@example.com', password: 'password123')
    user.profiles << Profile.create!(name: 'Sem estoque')
    sign_in user

    get ai_stock_agent_path
    assert_redirected_to root_path
    get ai_stock_rules_path
    assert_redirected_to root_path
    assert_no_difference(-> { AiRule.count }) { post ai_stock_rules_path, params: { ai_rule: { title: 'X', body: 'Y' } } }
  end

  test 'Em ação mostra o retrato de estoque e as últimas perguntas, e o card tem o botão' do
    sign_in @admin
    @admin.ai_chat_messages.create!(agent: 'estoque', role: 'user', content: 'Quanto tem de TAI-1435 no Log02?')
    @admin.ai_chat_messages.create!(agent: 'estoque', role: 'assistant', content: 'No Correios agora: **12** peças.')

    get ai_stock_agent_path
    assert_response :success
    assert_match 'Reservas do Honey', response.body
    assert_match 'Quanto tem de TAI-1435 no Log02?', response.body
    assert_match 'No Correios agora: 12 peças.', response.body
    assert_select "nav.ai-tabs a[href='#{ai_stock_rules_path}']"

    get agents_path
    assert_select ".ai-agent-card a[href='#{ai_stock_agent_path}']", text: /Em ação/
    assert_select ".ai-agent-card a[href='#{ai_stock_rules_path}']"
  end

  test 'parâmetros: cria, edita, desliga e exclui sem mexer nas regras do Agente de Completude' do
    sign_in @admin
    completude = AiRule.completude.count

    post ai_stock_rules_path, params: { ai_rule: { title: 'Estoque baixo', body: 'Menos de 10 peças no disponível real.', area_list: ['estoque_calculo'] } }
    rule = AiRule.last
    assert_redirected_to ai_stock_rules_path(anchor: "regra-#{rule.id}")
    assert_equal ['estoque_calculo', 'equipe', @admin], [rule.areas, rule.source, rule.user]
    assert_equal completude, AiRule.completude.count

    get ai_stock_rules_path
    assert_response :success
    assert_match 'Estoque baixo', response.body
    assert_select "input[type=checkbox][value='estoque_calculo'][checked]"

    patch ai_stock_rule_path(rule), params: { ai_rule: { active: false } }
    assert_not rule.reload.active
    delete ai_stock_rule_path(rule)
    assert_not AiRule.exists?(rule.id)

    # regra do Completude não se edita por aqui, nem parâmetro de estoque pela tela do Completude
    other = AiRule.completude.first
    delete ai_stock_rule_path(other)
    assert AiRule.exists?(other.id)
    stock = AiRule.create!(title: 'P', body: 'B', areas: 'estoque', source: 'equipe')
    delete ai_rule_path(stock)
    assert AiRule.exists?(stock.id)
  end

  test 'parâmetros de estoque não entram nas regras do Completude e vice-versa' do
    stock = AiRule.create!(title: 'Planilha por SKU', body: 'Ordene por SKU.', areas: 'estoque_relatorio', source: 'equipe')
    other = AiRule.create!(title: 'Regra só do completude XYZ', body: 'NÃO DEVE APARECER', areas: 'ncm', source: 'equipe')
    assert_not_includes AiRule.for_areas(:ncm, :fila, :endereco, :nota_fiscal), stock
    assert_not AiRule.new(title: 'x', body: 'y', areas: 'ncm,estoque').valid?

    prompt = Ai::StockChat.new(@admin, Ai::Agents::ESTOQUE).send(:system_prompt)
    assert_includes prompt, "(#{stock.id}) [Planilhas e relatórios] Planilha por SKU: Ordene por SKU."
    assert_not_includes prompt, other.body
  end

  test 'o agente grava e atualiza parâmetro pedido na conversa' do
    chat = Ai::StockChat.new(@admin, Ai::Agents::ESTOQUE)
    tools, call = chat.send(:toolbox)
    assert(tools.any? { |t| t.dig(:function, :name) == 'gravar_parametro' })

    result = JSON.parse(call.call('gravar_parametro', { 'titulo' => 'Estoque baixo', 'texto' => 'Abaixo de 10.', 'area' => 'estoque_calculo' }))
    rule = AiRule.find(result['id'])
    assert_equal ['Estoque baixo', 'estoque_calculo', true], [rule.title, rule.areas, rule.active]

    call.call('gravar_parametro', { 'id' => rule.id, 'titulo' => 'Estoque baixo', 'texto' => 'Abaixo de 5.', 'area' => 'estoque_calculo' })
    assert_equal 'Abaixo de 5.', rule.reload.body
    assert AiChatAction.where(agent: 'estoque', tool: 'gravar_parametro', ok: true).count == 2

    other = AiRule.completude.first
    error = JSON.parse(call.call('gravar_parametro', { 'id' => other.id, 'titulo' => 'x', 'texto' => 'y', 'area' => 'estoque' }))
    assert error['erro']
    assert_not_equal 'x', other.reload.title
  end
end
