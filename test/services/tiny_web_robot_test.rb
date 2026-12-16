require 'test_helper'
require 'socket'

# O robô roda num Chrome sem tela de verdade contra uma cópia mínima da tela de nota do Tiny, servida aqui mesmo
# (test/fixtures/files/tiny_robot/nota.html). Sem Chrome na máquina, os testes de tela são pulados.
class TinyWebRobotTest < ActiveSupport::TestCase
  PAGE = Rails.root.join('test/fixtures/files/tiny_robot/nota.html').read
  LOGIN = '<html><body><form><input name="username"><input name="password" type="password"></form></body></html>'.freeze

  # Servidor HTTP mínimo: com o cookie sess=ok devolve a nota; sem ele, a tela de login.
  def self.server
    @server ||= begin
      tcp = TCPServer.new('127.0.0.1', 0)
      Thread.new do
        loop do
          client = tcp.accept
          head = +''
          while (line = client.gets) && line != "\r\n"
            head << line
          end
          body = head.match?(/^Cookie:.*\bsess=ok\b/i) ? PAGE : LOGIN
          client.write("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          client.close
        rescue StandardError
          client&.close
        end
      end
      "http://127.0.0.1:#{tcp.addr[1]}"
    end
  end

  def chrome?
    (ENV["TINY_ROBOT_CHROME_PATH"].presence || Ferrum::Browser::Options::Chrome.options.detect_path).present?
  rescue StandardError
    false
  end

  def robot(cookies: { 'sess' => 'ok' })
    TinyWebRobot.new(base_url: self.class.server, cookies:, timeout: 15)
  end

  test 'troca para a empresa da nota, abre a edição, preenche o bairro e salva' do
    skip 'Chrome não instalado' unless chrome?

    bot = robot
    assert bot.fix_invoice!(921_238_391, bairro: 'Setor Habitacional Jardim Botânico', cidade: 'ignorada')
    assert_includes bot.log, 'Trocando para a empresa 25.405.327/0003-36'
    assert_includes bot.log, 'Preenchendo bairro: Setor Habitacional Jardim Botânico'
    refute bot.log.any? { |l| l.include?('cidade') }
  end

  test 'aviso do Tiny ao salvar vira Error com a mensagem, sem dar como salvo' do
    skip 'Chrome não instalado' unless chrome?

    error = assert_raises(TinyWebRobot::Error) { robot.fix_invoice!(1, complemento: 'Casa 2') }
    assert_includes error.message, 'O campo Bairro é obrigatório'
  end

  test 'sem a sessão o Tiny pede login: SessionExpired' do
    skip 'Chrome não instalado' unless chrome?

    assert_raises(TinyWebRobot::SessionExpired) { robot(cookies: { 'outro' => '1' }).fix_invoice!(1, bairro: 'Centro') }
  end

  test 'nada para preencher não abre o navegador' do
    error = assert_raises(TinyWebRobot::Error) { robot.fix_invoice!(1, cep: '30000000') }
    assert_includes error.message, 'Nada para preencher'
  end

  test 'lê o cookie colado como cabeçalho ou como JSON exportado' do
    assert_equal({ 'a' => '1', 'TINYSESSID' => 'x=y' }, TinyWebRobot.parse_cookies('cookie: a=1; TINYSESSID=x=y'))
    assert_equal({ 'b' => '2' }, TinyWebRobot.parse_cookies('[{"name":"b","value":"2","domain":"erp.olist.com"}]'))
    assert_empty TinyWebRobot.parse_cookies('nada aqui')
  end
end
