# Melhorias Honey: todo usuário sugere; só admin vê as de todos e responde.
class HoneySuggestionsController < ApplicationController
  before_action :admin_only!, only: :update
  before_action :load_suggestion, only: %i[show update]

  def index
    @suggestion = HoneySuggestion.new(link: params[:link])
    load_list
  end

  def create
    @suggestion = HoneySuggestion.new(suggestion_params.merge(user: current_user))
    if @suggestion.save
      redirect_to honey_suggestions_path, notice: 'Sugestão enviada! Obrigado por ajudar a melhorar o Honey.'
    else
      load_list
      render :index, status: :unprocessable_entity
    end
  end

  def show; end

  def update
    if @suggestion.respond!(by: current_user, response: params.dig(:honey_suggestion, :response),
                            status: params.dig(:honey_suggestion, :status),
                            files: params.dig(:honey_suggestion, :response_attachments))
      redirect_to honey_suggestion_path(@suggestion), notice: 'Resposta salva.'
    else
      render :show, status: :unprocessable_entity
    end
  end

  private

  def load_suggestion
    @suggestion = HoneySuggestion.visible_to(current_user).find_by(id: params[:id])
    redirect_to honey_suggestions_path, alert: 'Sugestão não encontrada.' unless @suggestion
  end

  def load_list
    scope = HoneySuggestion.visible_to(current_user)
    @counts = scope.group(:status).count
    @status = params[:status].presence_in(HoneySuggestion::STATUSES.keys)
    scope = scope.where(status: @status) if @status
    @suggestions = scope.recent.includes(:user).with_attached_attachments.limit(200)
  end

  def suggestion_params
    params.require(:honey_suggestion).permit(:link, :notes, attachments: [])
  end
end
