# Agentes › Configuração: tudo dos agentes numa tela só (só admins). Para cada agente: ligado, modelo da OpenAI,
# passos por tarefa, consultas por passo e se pede aprovação antes de alterar dados; e quem recebe os avisos.
# O que é de um agente só (regras do Completude, parâmetros do Especialista, comandos do WhatsApp) fica na tela dele.
class AiSettingsController < ApplicationController
  before_action :admin_only!

  def show
    @agents = Ai::Agents::ALL
    @configs = @agents.to_h { |a| [a.key, AiAgentConfig.for(a)] }
    @setting = AiAgentSetting.current
    @configured = Ai::OpenAi.configured?
    @users = User.active.includes(:profiles).order(:name).to_a
    @queue = agents_queue
    @runs = AiRun.where('created_at > ?', 1.day.ago).group(:agent, :status).count
    @tiny_robot = { configured: TinyWebRobot.configured?, status: TinyWebRobot.status, waiting: AddressCorrection.awaiting_tiny_fix.count }
  end

  def update
    errors = []
    Ai::Agents::ALL.each do |agent|
      attrs = params.dig(:agents, agent.key)&.permit(:enabled, :model, :max_steps, :max_tool_rounds, :require_approval)
      next unless attrs

      config = AiAgentConfig.for(agent)
      if agent.key == 'completude' && attrs.key?(:enabled)
        AiAgentSetting.current.update!(enabled: attrs.delete(:enabled) == '1')
      end
      errors.concat(config.errors.full_messages.map { |m| "#{agent.short}: #{m}" }) unless config.update(attrs)
    end
    if params.key?(:alert_user_ids)
      AiAgentSetting.current.update!(alert_user_ids: Array(params[:alert_user_ids]).map(&:to_i).reject(&:zero?).uniq)
    end

    if errors.any?
      redirect_to ai_settings_path, alert: errors.to_sentence
    else
      redirect_to ai_settings_path, notice: 'Configuração dos agentes salva. Vale a partir da próxima tarefa.'
    end
  end

  private

  # Fila do worker dos agentes: quantas esperam e há quanto tempo a mais antiga espera.
  def agents_queue
    return nil if Rails.env.test?

    require 'sidekiq/api'
    %w[ai_chat agents].to_h { |name| q = Sidekiq::Queue.new(name); [name, { size: q.size, latency: q.latency.round }] }
  rescue StandardError
    nil
  end
end
