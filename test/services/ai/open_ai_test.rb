require 'test_helper'

class Ai::OpenAiTest < ActiveSupport::TestCase
  CHAT = Ai::OpenAi::ENDPOINT
  RESPONSES = Ai::OpenAi::Responses::ENDPOINT
  TOOLS = [{ type: 'function', function: { name: 'consultar_pedido', description: 'Consulta um pedido',
                                           parameters: { type: 'object', properties: { numero: { type: 'string' } } } } }].freeze

  def setup
    WebMock.reset_executed_requests!
    @env = ENV['OPENAI_API_KEY']
    ENV['OPENAI_API_KEY'] = 'sk-test'
  end

  def teardown
    @env ? ENV['OPENAI_API_KEY'] = @env : ENV.delete('OPENAI_API_KEY')
  end

  test 'GPT-6 com ferramentas vai pelo /v1/responses e a resposta volta no formato do chat' do
    stub_request(:post, RESPONSES).to_return(status: 200, body: {
      output: [{ type: 'reasoning', summary: [] },
               { type: 'message', role: 'assistant', content: [{ type: 'output_text', text: 'Vou consultar.' }] },
               { type: 'function_call', call_id: 'call_9', name: 'consultar_pedido', arguments: '{"numero":"189"}' }]
    }.to_json)

    messages = [{ 'role' => 'system', 'content' => 'Você ajuda a equipe.' },
                { 'role' => 'user', 'content' => 'XML do pedido 189' },
                { 'role' => 'assistant', 'content' => nil,
                  'tool_calls' => [{ 'id' => 'call_1', 'type' => 'function', 'function' => { 'name' => 'consultar_pedido', 'arguments' => '{}' } }] },
                { 'role' => 'tool', 'tool_call_id' => 'call_1', 'content' => '{"ok":true}' }]
    reply = Ai::OpenAi.chat(messages:, tools: TOOLS, model: 'gpt-6.3-astra')

    assert_equal 'Vou consultar.', reply['content']
    assert_equal [{ 'id' => 'call_9', 'type' => 'function', 'function' => { 'name' => 'consultar_pedido', 'arguments' => '{"numero":"189"}' } }],
                 reply['tool_calls']
    assert_requested(:post, RESPONSES) do |req|
      sent = JSON.parse(req.body)
      assert_equal 'gpt-6.3-astra', sent['model']
      assert_equal false, sent['store']
      assert_nil sent['temperature']
      assert_equal [{ 'type' => 'function', 'name' => 'consultar_pedido', 'description' => 'Consulta um pedido',
                      'parameters' => { 'type' => 'object', 'properties' => { 'numero' => { 'type' => 'string' } } }, 'strict' => false }],
                   sent['tools']
      assert_equal [{ 'role' => 'system', 'content' => 'Você ajuda a equipe.' },
                    { 'role' => 'user', 'content' => 'XML do pedido 189' },
                    { 'type' => 'function_call', 'call_id' => 'call_1', 'name' => 'consultar_pedido', 'arguments' => '{}' },
                    { 'type' => 'function_call_output', 'call_id' => 'call_1', 'output' => '{"ok":true}' }],
                   sent['input']
    end
    assert_not_requested(:post, CHAT)
  end

  test 'sem ferramentas, ou com modelo antigo, continua no chat/completions' do
    stub_request(:post, CHAT).to_return(status: 200, body: { choices: [{ message: { role: 'assistant', content: 'Oi' } }] }.to_json)

    assert_equal 'Oi', Ai::OpenAi.chat(messages: [{ role: 'user', content: 'oi' }], model: 'gpt-6.3-astra')['content']
    assert_equal 'Oi', Ai::OpenAi.chat(messages: [{ role: 'user', content: 'oi' }], tools: TOOLS, model: 'gpt-4.1')['content']
    assert_requested(:post, CHAT, times: 2)
    assert_not_requested(:post, RESPONSES)
  end

  test 'erro do /v1/responses vira Failure com a mensagem da OpenAI' do
    stub_request(:post, RESPONSES).to_return(status: 400, body: { error: { message: 'modelo inválido' } }.to_json)

    error = assert_raises(Ai::OpenAi::Failure) { Ai::OpenAi.chat(messages: [{ role: 'user', content: 'oi' }], tools: TOOLS, model: 'gpt-6.2-sol') }
    assert_equal 'OpenAI respondeu 400: modelo inválido', error.message
  end
end
