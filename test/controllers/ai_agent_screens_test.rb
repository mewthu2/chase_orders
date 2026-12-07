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
end
