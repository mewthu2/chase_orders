require 'test_helper'
require 'minitest/mock'
require_relative '../support/fake_redis'

class TinyRobotFixJobTest < ActiveJob::TestCase
  # Robô de mentira: registra o que preencheria; error: o que levantar.
  class FakeRobot
    attr_reader :calls, :log

    def initialize(error = nil)
      @error = error
      @calls = []
      @log = ['passo']
    end

    def fix_invoice!(id, values)
      raise @error if @error

      @calls << [id, values]
      true
    end
  end

  def setup
    @real_redis = $redis
    $redis = ::FakeRedis.new
    @env = ENV.to_h.slice('TOKEN_TINY3_PRODUCTION')
    ENV['TOKEN_TINY3_PRODUCTION'] = 'tiny3'
    TinyWebRobot.save_session!('TINYSESSID=abc; outro=1', by: 'Teste')
    @correction = AddressCorrection.create!(tiny_order_id: '921238390', bairro: 'Setor Habitacional Jardim Botânico', cep: '71680616')
    @correction.hold!("A nota fiscal não foi enviada, pois contêm erros O campo \"Bairro\" não foi preenchido ou está inválido.\n")
    @attempt = Attempt.create!(kinds: :create_correios_order, status: :success, tiny_order_id: 921_238_390,
                               id_nota_fiscal: 921_238_391, order_correios_id: 25_600_001)
  end

  def teardown
    $redis = @real_redis
    @env.each { |k, v| ENV[k] = v }
  end

  def nota(bairro) = { cliente: { bairro:, endereco: 'Residencial Maxximo Garden' }, situacao: '1' }.with_indifferent_access

  test 'enfileira uma vez por pedido a cada 6 horas, e só com sessão e campo que a tela aceita' do
    assert TinyRobotFixJob.enqueue_for(@correction)
    refute TinyRobotFixJob.enqueue_for(@correction)
    assert_enqueued_jobs 1, only: TinyRobotFixJob

    cep = AddressCorrection.create!(tiny_order_id: '921000002', cep: '30000000')
    cep.hold!('O campo "CEP" não foi preenchido ou está inválido.')
    refute TinyRobotFixJob.enqueue_for(cep)

    TinyWebRobot.clear_session!
    refute TinyRobotFixJob.fixable?(@correction)
  end

  test 'preenche o bairro na nota, confere pela API, registra e emite' do
    robot = FakeRobot.new
    emitted = []
    TinyWebRobot.stub(:new, robot) do
      Tiny::Invoices.stub(:obtain_invoice, nota('Setor Habitacional Jardim Botânico')) do
        InvoiceEmitionsJob.stub(:perform_now, ->(*args) { emitted << args }) do
          TinyRobotFixJob.perform_now(@correction.id)
        end
      end
    end

    assert_equal [[921_238_391, { bairro: 'Setor Habitacional Jardim Botânico' }]], robot.calls
    assert_equal [['one', @attempt]], emitted
    fix = AiFix.last
    assert_equal %w[aplicada robo_tiny], [fix.status, fix.source]
    assert_equal 'Emissão da nota (site) · pedido Tiny 921238390', fix.subject
    assert_includes fix.summary, 'Bairro "Setor Habitacional Jardim Botânico"'
    assert TinyWebRobot.status['ok_at'].present?
  end

  test 'tela salvou mas a API não mostra o bairro: falha avisada, sem emitir' do
    TinyWebRobot.stub(:new, FakeRobot.new) do
      Tiny::Invoices.stub(:obtain_invoice, nota('')) do
        InvoiceEmitionsJob.stub(:perform_now, ->(*) { flunk 'não deveria emitir' }) do
          TinyRobotFixJob.perform_now(@correction.id)
        end
      end
    end

    fix = AiFix.last
    assert_equal 'falhou', fix.status
    assert_includes fix.summary, 'continua sem bairro'
    assert_includes fix.summary, 'Já corrigi no Tiny'
  end

  test 'sessão caída: um aviso só no sino e o pedido volta para o robô quando colarem outra' do
    TinyRobotFixJob.enqueue_for(@correction)
    2.times do
      TinyWebRobot.stub(:new, FakeRobot.new(TinyWebRobot::SessionExpired.new('O Tiny mandou para a tela de login.'))) do
        TinyRobotFixJob.perform_now(@correction.id)
      end
    end

    alerts = AiFix.where(subject: TinyWebRobot::SESSION_ALERT)
    assert_equal 1, alerts.count
    assert_equal 'falhou', alerts.sole.status
    assert TinyWebRobot.status['expired_at'].present?
    assert TinyRobotFixJob.enqueue_for(@correction), 'a trava de 6h foi liberada'

    TinyWebRobot.session_ok!
    assert_equal 'superado', alerts.sole.reload.status
  end
end
