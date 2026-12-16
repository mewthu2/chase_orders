# Agentes › Configuração › Robô do Tiny (só admins): a sessão que o robô de tela usa (TinyWebRobot). A pessoa entra
# no Tiny no navegador (o login tem verificação anti-robô) e cola aqui o cabeçalho Cookie; o Honey testa na hora.
class TinyRobotsController < ApplicationController
  before_action :admin_only!

  def update
    count = TinyWebRobot.save_session!(params[:session].to_s, by: current_user.name)
    case TinyWebRobot.keep_alive!(force: true)
    when true
      redirect_to ai_settings_path(anchor: 'robo-tiny'), notice: "Sessão do Tiny salva (#{count} cookies) e funcionando. O robô já pode corrigir as notas."
    when false
      redirect_to ai_settings_path(anchor: 'robo-tiny'), alert: 'Sessão salva, mas o Tiny pediu login com ela. Confira se copiou o cookie de uma aba logada.'
    else
      redirect_to ai_settings_path(anchor: 'robo-tiny'), alert: "Sessão salva, mas não deu para testar agora: #{TinyWebRobot.status['error']}"
    end
  rescue TinyWebRobot::Error => e
    redirect_to ai_settings_path(anchor: 'robo-tiny'), alert: e.message
  end

  def test
    ok = TinyWebRobot.keep_alive!(force: true)
    message = { true => ['notice', 'A sessão do Tiny está funcionando.'],
                false => ['alert', 'A sessão do Tiny caiu: entre no Tiny e cole a sessão nova.'],
                nil => ['alert', TinyWebRobot.configured? ? "Não deu para testar: #{TinyWebRobot.status['error']}" : 'Nenhuma sessão colada.'] }[ok]
    redirect_to ai_settings_path(anchor: 'robo-tiny'), message[0].to_sym => message[1]
  end

  def destroy
    TinyWebRobot.clear_session!
    redirect_to ai_settings_path(anchor: 'robo-tiny'), notice: 'Sessão do Tiny removida. O robô para até alguém colar outra.'
  end
end
