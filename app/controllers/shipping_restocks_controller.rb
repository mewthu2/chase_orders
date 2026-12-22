# Pendências › O que falta: saldo dos produtos no outro armazém dos Correios (painel dentro de um Turbo Frame) e a
# transferência B2B ⇄ B2C gerada com um clique. As mesmas permissões da tela de Transferências.
class ShippingRestocksController < ApplicationController
  before_action :authenticate_user!
  guard_screen :b2b_transfers

  def show
    @restock = Shipping::Restock.new(channel, needs)
    render layout: false
  end

  def create
    restock = Shipping::Restock.new(channel, needs)
    order = restock.create!(current_user)
    next_step = order.b2c_to_b2b? ? 'Ela não vai ao Correios: emita a nota de transferência e a de remessa na aba Nota fiscal.' : 'Confira e aprove em Log02 › Pedidos p/ Aprovar para ela seguir.'
    redirect_to edit_b2c_transfer_path(order), notice: "Transferência #{restock.direction_label} ##{order.id} gerada com #{order.b2b_order_items.sum(&:quantity)} peça(s). #{next_step}"
  rescue Shipping::Restock::Error => e
    redirect_to pendencies_path_for_channel, alert: "A transferência não foi gerada. #{e.message}"
  end

  private

  def channel = params[:channel].presence_in(Shipping::Restock::DIRECTIONS.keys) || 'b2c'

  # items: { "0" => { sku:, quantity:, selected: } }; na criação só entram as linhas marcadas.
  def needs
    rows = params.permit(items: %i[sku quantity selected])[:items].to_h.values
    rows = rows.select { |r| r[:selected] == '1' } if action_name == 'create'
    rows.each_with_object(Hash.new(0)) { |r, acc| acc[r[:sku].to_s] += r[:quantity].to_i }
  end

  def pendencies_path_for_channel = channel == 'b2b' ? pendencies_b2b_dashboard_index_path : pendencies_dashboard_index_path
end
