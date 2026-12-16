require 'test_helper'
require 'minitest/mock'
require_relative '../support/fake_redis'

class TinyRobotsControllerTest < ActionDispatch::IntegrationTest
  def setup
    @real_redis = $redis
    $redis = ::FakeRedis.new
    @admin = User.create!(name: 'Admin Robô', email: 'admin_robo@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    @user = User.create!(name: 'Equipe Robô', email: 'equipe_robo@example.com', password: 'password123')
  end

  def teardown
    $redis = @real_redis
  end

  test 'a configuração mostra o robô sem sessão e o admin cola, testa e remove a sessão' do
    sign_in @admin
    get ai_settings_path
    assert_response :success
    assert_select '#robo-tiny .tr-state', text: /Sem sessão/
    assert_select '#robo-tiny textarea[name=session]'

    TinyWebRobot.stub(:keep_alive!, ->(**) { TinyWebRobot.session_ok!; true }) do
      patch tiny_robot_path, params: { session: 'cookie: TINYSESSID=abc; outro=1' }
    end
    assert_redirected_to ai_settings_path(anchor: 'robo-tiny')
    assert_match 'funcionando', flash[:notice]
    assert_equal({ 'TINYSESSID' => 'abc', 'outro' => '1' }, TinyWebRobot.session_cookies)

    get ai_settings_path
    assert_select '#robo-tiny .tr-state', text: /Funcionando/
    assert_select '#robo-tiny', text: /por Admin Robô/

    TinyWebRobot.stub(:keep_alive!, false) { post test_tiny_robot_path }
    assert_match 'caiu', flash[:alert]

    delete tiny_robot_path
    refute TinyWebRobot.configured?
  end

  test 'texto sem cookie não salva e quem não é admin não mexe' do
    sign_in @admin
    patch tiny_robot_path, params: { session: 'nada aqui' }
    assert_match 'Não achei nenhum cookie', flash[:alert]
    refute TinyWebRobot.configured?

    sign_out @admin
    sign_in @user
    patch tiny_robot_path, params: { session: 'TINYSESSID=abc' }
    refute TinyWebRobot.configured?
  end
end
