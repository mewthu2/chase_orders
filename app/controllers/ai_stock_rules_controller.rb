# Parâmetros do Agente Especialista do Honey (estoque): o que a equipe define e ele segue em toda resposta. Ficam em
# AiRule com áreas "estoque…" (não se misturam com as regras do Agente de Completude). Só admins.
class AiStockRulesController < ApplicationController
  before_action :require_stock_agent!

  def index
    @agent = Ai::Agents::ESTOQUE
    @rules = AiRule.stock.ordered.includes(:user).to_a
  end

  def create
    rule = AiRule.new(rule_params.merge(source: 'equipe', user: current_user))
    rule.area_list = params.dig(:ai_rule, :area_list).presence || ['estoque']
    rule.position = (AiRule.stock.maximum(:position) || 0) + 10 if rule.position.to_i.zero?
    if rule.save
      redirect_to ai_stock_rules_path(anchor: "regra-#{rule.id}"), notice: "Parâmetro \"#{rule.title}\" criado. O agente já usa na próxima pergunta."
    else
      redirect_to ai_stock_rules_path, alert: rule.errors.full_messages.to_sentence
    end
  end

  def update
    rule = AiRule.stock.find(params[:id])
    rule.assign_attributes(rule_params)
    rule.area_list = params.dig(:ai_rule, :area_list) if params.dig(:ai_rule, :area_list)
    if rule.save
      redirect_to ai_stock_rules_path(anchor: "regra-#{rule.id}"),
                  notice: "Parâmetro \"#{rule.title}\" #{rule.saved_change_to_active? ? (rule.active ? 'ligado' : 'desligado') : 'salvo'}."
    else
      redirect_to ai_stock_rules_path, alert: rule.errors.full_messages.to_sentence
    end
  end

  def destroy
    rule = AiRule.stock.find(params[:id])
    rule.destroy!
    redirect_to ai_stock_rules_path, notice: "Parâmetro \"#{rule.title}\" excluído."
  end

  private

  def rule_params
    params.require(:ai_rule).permit(:title, :body, :active, :position)
  end

  def require_stock_agent!
    redirect_to root_path, alert: 'Acesso negado.' unless Ai::Agents::ESTOQUE.can?(current_user)
  end
end
