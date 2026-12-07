require 'test_helper'
require 'turbo/broadcastable/test_helper'

class AiAlertTest < ActiveSupport::TestCase
  include ActionCable::TestHelper
  include Turbo::Broadcastable::TestHelper

  def setup
    @admin = User.create!(name: 'Admin Aviso', email: 'admin_aviso@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    @other = User.create!(name: 'Fiscal Aviso', email: 'fiscal_aviso@example.com', password: 'password123')
  end

  def stuck_fix(subject = 'Pedido Tiny 1')
    AiFix.create!(kind: 'endereco', status: 'sem_alteracao', subject: subject, summary: 'A IA não corrigiu o endereço.')
  end

  test 'caso que o agente não resolveu vira aviso para os admins, na hora, pelo WebSocket' do
    stuck_fix
    streams = capture_turbo_stream_broadcasts([@admin, AiAlert::STREAM])
    assert_equal %w[toasts aiAlertList aiAlertCount], streams.map { |s| s['target'] }

    alert = AiAlert.last
    assert_equal [@admin, false], [alert.user, alert.read?]
    assert_equal 0, AiAlert.where(user: @other).count
  end

  test 'o que o agente corrigiu não avisa ninguém' do
    assert_no_difference -> { AiAlert.count } do
      AiFix.create!(kind: 'ncm', status: 'aplicada', subject: 'LEG-1', summary: 'NCM gravado.')
    end
  end

  test 'o mesmo caso só avisa de novo depois de 24 horas' do
    stuck_fix
    assert_no_difference(-> { AiAlert.count }) { stuck_fix }

    AiAlert.update_all(created_at: 25.hours.ago)
    assert_difference(-> { AiAlert.count }, 1) { stuck_fix }
    assert_difference(-> { AiAlert.count }, 1) { stuck_fix('Pedido Tiny 2') }
  end

  test 'avisa quem foi escolhido na configuração do agente' do
    AiAgentSetting.current.update!(alert_user_ids: [@other.id])

    stuck_fix
    assert_turbo_stream_broadcasts [@other, AiAlert::STREAM], count: 3
    assert_no_turbo_stream_broadcasts [@admin, AiAlert::STREAM]
    assert_equal [@other], AiAlert.all.map(&:user)
  end
end
