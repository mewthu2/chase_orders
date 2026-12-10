# Regras do Agente de Completude de Pedidos (só admin): criar, editar, ligar/desligar e excluir.
class AiRulesController < ApplicationController
  # Regras do agente: quem tem Editar no agente cria, muda e apaga.
  guard_screen :agent_completude, actions: { create: :edit, update: :edit, destroy: :edit }

  def create
    rule = AiRule.new(rule_params.merge(source: 'equipe', user: current_user))
    rule.area_list = params.dig(:ai_rule, :area_list)
    rule.position = (AiRule.maximum(:position) || 0) + 10 if rule.position.to_i.zero?
    if rule.save
      redirect_to ai_agent_path(anchor: "regra-#{rule.id}"), notice: "Regra \"#{rule.title}\" criada. A IA já usa no próximo caso."
    else
      redirect_to ai_agent_path, alert: rule.errors.full_messages.to_sentence
    end
  end

  def update
    rule = AiRule.completude.find(params[:id])
    rule.assign_attributes(rule_params)
    rule.area_list = params.dig(:ai_rule, :area_list) if params.dig(:ai_rule, :area_list)
    if rule.save
      redirect_to ai_agent_path(anchor: "regra-#{rule.id}"), notice: "Regra \"#{rule.title}\" #{rule.saved_change_to_active? ? (rule.active ? 'ligada' : 'desligada') : 'salva'}."
    else
      redirect_to ai_agent_path, alert: rule.errors.full_messages.to_sentence
    end
  end

  def destroy
    rule = AiRule.completude.find(params[:id])
    rule.destroy!
    redirect_to ai_agent_path, notice: "Regra \"#{rule.title}\" excluída."
  end

  private

  def rule_params
    params.require(:ai_rule).permit(:title, :body, :active, :position)
  end
end
