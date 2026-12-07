require 'test_helper'
require 'webmock/minitest'

class Ai::NcmFixerTest < ActiveSupport::TestCase
  OPENAI = 'https://api.openai.com/v1/chat/completions'.freeze

  def setup
    WebMock.reset_executed_requests!
    AiRule.import_docs!
    @env = ENV.to_h.slice('OPENAI_API_KEY', 'AI_DOCTOR')
    ENV['OPENAI_API_KEY'] = 'sk-test'
    ENV.delete('AI_DOCTOR')
    3.times { |i| Product.create!(sku: "TOP-10#{i}-P", shopify_product_name: "Top Pure Seamless Cor #{i}", ncm: '61143000') }
    3.times { |i| Product.create!(sku: "LEG-20#{i}-P", shopify_product_name: "Legging Brawny Cor #{i}", ncm: '61046300') }
  end

  def teardown
    %w[OPENAI_API_KEY AI_DOCTOR].each { |k| @env.key?(k) ? ENV[k] = @env[k] : ENV.delete(k) }
  end

  def openai_answers(decisions)
    body = { choices: [{ message: { content: { decisions: decisions }.to_json } }] }
    stub_request(:post, OPENAI).to_return(status: 200, body: body.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  test 'copia o NCM de outro tamanho do mesmo modelo, sem chamar a IA' do
    Product.create!(sku: 'LEG-1791-M', shopify_product_name: 'Legging Micro Chip', ncm: '61046300', origin: 0)
    missing = Product.create!(sku: 'LEG-1791-P', shopify_product_name: 'Legging Micro Chip')

    assert_equal ['LEG-1791-P'], Ai::NcmFixer.call(['LEG-1791-P'])

    assert_equal '61046300', missing.reload.ncm
    fix = AiFix.last
    assert_equal %w[ncm aplicada modelo_irmao LEG-1791], [fix.kind, fix.status, fix.source, fix.subject]
    assert_not_requested :post, OPENAI
  end

  test 'sem irmão, a IA escolhe um NCM permitido e ele é gravado em todos os tamanhos' do
    p = Product.create!(sku: 'SOH-1780-P', shopify_product_name: 'Soho T-shirt Micro Chip')
    g = Product.create!(sku: 'SOH-1780-G', shopify_product_name: 'Soho T-shirt Micro Chip')
    openai_answers([{ model: 'SOH-1780', ncm: '6109.90.00', origin: 0, confidence: 0.82, reason: 'Camiseta de malha sintética.' }])

    fixed = Ai::NcmFixer.call(%w[SOH-1780-P SOH-1780-G])

    assert_equal %w[SOH-1780-P SOH-1780-G].sort, fixed.sort
    assert_equal %w[61099000 61099000], [p.reload.ncm, g.reload.ncm]
    fix = AiFix.last
    assert_equal ['aplicada', 'ia', 'Camiseta de malha sintética.'], [fix.status, fix.source, fix.reasoning]
    assert_requested(:post, OPENAI) { |req| req.body.include?('SOH-1780') && req.body.include?('Soho T-shirt Micro Chip') }
  end

  test 'NCM fora da lista permitida é recusado e o modelo só volta para a IA depois de um tempo' do
    product = Product.create!(sku: 'TAI-1783-P', shopify_product_name: 'Tailor Ballet')
    openai_answers([{ model: 'TAI-1783', ncm: '12345678', origin: 0, confidence: 0.9, reason: 'chute' }])

    assert_empty Ai::NcmFixer.call(['TAI-1783-P'])
    assert_nil product.reload.ncm
    assert_equal 'sem_alteracao', AiFix.last.status

    assert_empty Ai::NcmFixer.call(['TAI-1783-P'])
    assert_requested :post, OPENAI, times: 1
  end

  test 'OpenAI fora do ar fica registrado e não quebra a nota' do
    Product.create!(sku: 'MAC-5-P', shopify_product_name: 'Macacão')
    stub_request(:post, OPENAI).to_return(status: 500, body: { error: { message: 'boom' } }.to_json)

    assert_empty Ai::NcmFixer.call(['MAC-5-P'])
    assert_equal 'falhou', AiFix.last.status
  end

  test 'desligada com AI_DOCTOR=off' do
    Product.create!(sku: 'LEG-1-M', ncm: '61046300')
    product = Product.create!(sku: 'LEG-1-P')
    ENV['AI_DOCTOR'] = 'off'

    assert_empty Ai::NcmFixer.call(['LEG-1-P'])
    assert_nil product.reload.ncm
  end

  test 'a lista permitida tem os NCMs das regras e os do catálogo, sem 00000000' do
    3.times { |i| Product.create!(sku: "X-#{i}", ncm: '00000000') }
    allowed = Ai::NcmFixer.allowed_ncms

    assert_includes allowed, '61099000'
    assert_includes allowed, '61143000'
    assert_not_includes allowed, '00000000'
  end
end
