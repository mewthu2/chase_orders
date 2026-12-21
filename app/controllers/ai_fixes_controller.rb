# Correções da IA: o que a IA fez sozinha nos pedidos, produtos e notas que não integravam (Ai::Doctor).
class AiFixesController < ApplicationController
  # Avaliar e sugerir correção viram regra aprendida: quem tem Editar no agente ensina.
  guard_screen :agent_completude, actions: { run: :execute, feedback: :edit, suggest: :edit }

  def index
    @scope = AiFix.recent
    @configured = Ai::OpenAi.configured?
    @enabled = AiAgentSetting.current.enabled && ENV['AI_DOCTOR'] != 'off'
  end

  # "Rodar agora": varre NCM, CEP e notas rejeitadas em segundo plano.
  def run
    AiDoctorJob.perform_later
    redirect_to back_path(ai_fixes_path), notice: 'O agente está analisando os pedidos parados em segundo plano. Atualize a página em alguns minutos.'
  end

  # Avaliação da equipe: vira regra aprendida; "Errado" com o valor certo corrige o dado agora.
  def feedback
    fix = AiFix.find(params[:id])
    done = Ai::Learning.feedback!(fix, verdict: params[:verdict], note: params[:note], correct_value: params[:correct_value], user: current_user)
    redirect_to ai_fixes_path(params.permit(:q, :st, :page).to_h),
                notice: ['Obrigado! O agente aprendeu com essa avaliação.', done].compact.join(' ')
  rescue ArgumentError, ActiveRecord::RecordInvalid => e
    redirect_to ai_fixes_path, alert: e.message
  end

  # Caso que o agente não resolveu: o admin sugere a correção, que é aplicada agora e vira regra aprendida.
  def suggest
    fix = AiFix.find(params[:id])
    done = Ai::Learning.suggest!(fix, user: current_user, note: params[:note],
                                 values: params.permit(:ncm, :cep, :cidade, :uf, :bairro, :numero, :complemento).to_h)
    redirect_to back_path(ai_fixes_path(params.permit(:q, :st, :page).to_h)), notice: "#{done} O agente aprendeu como resolver casos assim."
  rescue ArgumentError, ActiveRecord::RecordInvalid => e
    redirect_to back_path(ai_fixes_path(params.permit(:q, :st, :page).to_h)), alert: e.message
  end

  private

  # Volta para a tela de onde veio (ex.: Pendências dos envios), só dentro do Honey.
  def back_path(default)
    back = params[:return_to].to_s
    back.start_with?('/') && !back.start_with?('//') ? back : default
  end
end
