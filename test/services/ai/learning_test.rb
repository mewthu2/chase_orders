require 'test_helper'
require 'webmock/minitest'

class Ai::LearningTest < ActiveSupport::TestCase
  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze

  def setup
    WebMock.reset_executed_requests!
    AiRule.import_docs!
    @env = ENV['OPENAI_API_KEY']
    ENV['OPENAI_API_KEY'] = 'sk-test'
    @user = User.create!(name: 'Fiscal', email: 'fiscal@example.com', password: 'password123')
    @p = Product.create!(sku: 'TAI-1783-P', shopify_product_name: 'Tailor Ballet Micro Chip')
    @m = Product.create!(sku: 'TAI-1783-M', shopify_product_name: 'Tailor Ballet Micro Chip')
    answer = { decisions: [{ model: 'TAI-1783', ncm: '61143000', origin: 0, confidence: 0.6, reason: 'Peça de malha sintética.' }] }
    stub_request(:post, OPENAI).to_return(status: 200, body: { choices: [{ message: { content: answer.to_json } }] }.to_json)
  end

  def teardown
    @env ? ENV['OPENAI_API_KEY'] = @env : ENV.delete('OPENAI_API_KEY')
  end

  test '"Errado" com o NCM certo corrige os SKUs agora e vira regra que entra no próximo prompt' do
    Ai::NcmFixer.call(%w[TAI-1783-P TAI-1783-M])
    fix = AiFix.last

    text = Ai::Learning.feedback!(fix, verdict: 'errado', user: @user, correct_value: '6104.63.00',
                                  note: 'Tailor Ballet é calça: parte de baixo é 61046300.')

    assert_equal 'NCM 61046300 gravado em 2 SKU(s) do modelo TAI-1783.', text
    assert_equal %w[61046300 61046300], [@p.reload.ncm, @m.reload.ncm]
    assert_equal ['errado', @user.id], [fix.reload.feedback, fix.feedback_user_id]
    rule = AiRule.last
    assert_equal ['aprendido', 'ncm', fix.id], [rule.source, rule.areas, rule.ai_fix_id]
    assert_includes rule.body, 'O certo é: 6104.63.00.'
    assert_includes rule.body, 'Tailor Ballet é calça'
    assert_includes Ai::Knowledge.for(:ncm), 'Aprendido com a equipe: NCM do produto: TAI-1783 (errado)'
    assert_not_includes Ai::Knowledge.for(:endereco), 'TAI-1783'
  end

  test 'trocar à mão o NCM que a IA gravou conta como "Errado"' do
    Ai::NcmFixer.call(%w[TAI-1783-P TAI-1783-M])
    @p.reload.update!(ncm: '61046300')

    Ai::Learning.ncm_changed_by_hand!(@p, before: '61143000', user: @user)

    assert_equal 'errado', AiFix.last.feedback
    assert_equal '61046300', @m.reload.ncm
    assert_match(/trocou à mão o NCM de TAI-1783-P de 61143000 para 61046300/, AiRule.last.body)
  end

  test 'confiança abaixo do mínimo configurado não grava' do
    AiAgentSetting.current.update!(min_confidence: 0.7)

    assert_empty Ai::NcmFixer.call(%w[TAI-1783-P])
    assert_nil @p.reload.ncm
    assert_match(/abaixo do mínimo configurado/, AiFix.last.summary)
  end

  test 'corretor desligado na tela não age' do
    AiAgentSetting.current.update!(ncm_enabled: false)

    assert_empty Ai::NcmFixer.call(%w[TAI-1783-P])
    assert_not_requested :post, OPENAI
  end

  test 'instruções gerais e regras da equipe entram no prompt; regra desligada não' do
    AiAgentSetting.current.update!(instructions: 'Micro Chip é poliamida.')
    AiRule.create!(title: 'Regra desligada', body: 'NÃO DEVE APARECER', areas: 'ncm', active: false)
    AiRule.create!(title: 'Saias', body: 'Saia é `61045300`.', areas: 'ncm')

    text = Ai::Knowledge.for(:ncm)

    assert text.start_with?("### Instruções gerais da equipe\nMicro Chip é poliamida.")
    assert_includes text, 'Saia é `61045300`.'
    assert_not_includes text, 'NÃO DEVE APARECER'
    assert_includes Ai::Knowledge.reference_ncms, '61045300'
  end

  test 'sugestão num NCM que o agente não resolveu: grava nos SKUs sem NCM e vira regra de como resolver' do
    fix = AiFix.create!(kind: 'ncm', status: 'sem_alteracao', subject: 'TAI-1783', summary: 'A IA não achou NCM seguro.')

    text = Ai::Learning.suggest!(fix, user: @user, note: 'Tailor é calça: 61046300.', values: { ncm: '6104.63.00' })

    assert_equal 'NCM 61046300 gravado em 2 SKU(s) do modelo TAI-1783.', text
    assert_equal %w[61046300 61046300], [@p.reload.ncm, @m.reload.ncm]
    assert_equal 'sugerido', fix.reload.feedback
    team = AiFix.last
    assert_equal %w[aplicada equipe], [team.status, team.source]
    rule = AiRule.last
    assert_equal %w[aprendido ncm], [rule.source, rule.areas]
    assert_includes rule.body, 'A equipe resolveu assim: NCM 61046300'
  end

  test 'sugestão de endereço confere o CEP no ViaCEP e grava a correção do pedido' do
    stub_request(:get, 'https://viacep.com.br/ws/88140000/json/')
      .to_return(status: 200, body: { cep: '88140-000', localidade: 'Santo Amaro da Imperatriz', uf: 'SC', bairro: '', ibge: '4215703' }.to_json, headers: { 'Content-Type' => 'application/json' })
    fix = AiFix.create!(kind: 'endereco', status: 'sem_alteracao', subject: 'Pedido Tiny 920963834', summary: 'A IA não corrigiu.')

    text = Ai::Learning.suggest!(fix, user: @user, note: 'CEP é de Santo Amaro: troque a cidade.', values: { cep: '88140-000' })

    correction = AddressCorrection.for('920963834')
    assert_equal ['88140000', 'Santo Amaro da Imperatriz', 'SC'], [correction.cep, correction.cidade, correction.uf]
    assert_includes text, 'Endereço do pedido 920963834 corrigido'
  end

  test 'sugestão de endereço sem CEP nem cidade: grava o bairro, ou só ensina quando nada muda' do
    fix = AiFix.create!(kind: 'endereco', status: 'sem_alteracao', subject: 'Pedido Tiny 920963834', summary: 'A IA não corrigiu.')
    text = Ai::Learning.suggest!(fix, user: @user, note: 'O bairro está no complemento.', values: { bairro: 'Residencial imperial', numero: '26' })
    assert_includes text, 'bairro: Residencial imperial, numero: 26'
    assert_equal %w[Residencial\ imperial 26], AddressCorrection.for('920963834').attributes.values_at('bairro', 'numero')
    assert_equal 'superado', fix.reload.status # a correção da equipe resolve o caso

    other = AiFix.create!(kind: 'endereco', status: 'sem_alteracao', subject: 'Pedido Tiny 920000001', summary: 'A IA não corrigiu.')
    text = Ai::Learning.suggest!(other, user: @user, note: 'Já corrigi no Tiny.', values: {})
    assert_includes text, 'Orientação registrada'
    assert_nil AddressCorrection.for('920000001')
  end

  test 'registro mais novo do mesmo caso tira os anteriores do Não corrigiu e lê os avisos deles' do
    admin = User.create!(name: 'Adm', email: 'adm_sup@example.com', password: 'password123')
    admin.profiles << Profile.find(Profile::ADMIN)
    old = AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Emissão da nota (site) · pedido Tiny 1', summary: 'x')
    assert_equal 1, AiAlert.unread.where(ai_fix: old).count
    other = AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Emissão da nota (site) · pedido Tiny 2', summary: 'x')

    newer = AiFix.create!(kind: 'fila', status: 'sem_alteracao', subject: 'Emissão da nota (site) · pedido Tiny 1', summary: 'y')

    assert_equal %w[superado sem_alteracao sem_alteracao], [old, other, newer].map { |f| f.reload.status }
    assert_equal 0, AiAlert.unread.where(ai_fix: old).count
  end

  test 'sugestão exige explicação e caso não resolvido' do
    fix = AiFix.create!(kind: 'ncm', status: 'sem_alteracao', subject: 'TAI-1783', summary: 'x')
    assert_raises(ArgumentError) { Ai::Learning.suggest!(fix, user: @user, note: '', values: { ncm: '61046300' }) }
    done = AiFix.create!(kind: 'ncm', status: 'aplicada', subject: 'TAI-1783', summary: 'x')
    assert_raises(ArgumentError) { Ai::Learning.suggest!(done, user: @user, note: 'ok', values: { ncm: '61046300' }) }
    assert_nil @p.reload.ncm
  end
end

