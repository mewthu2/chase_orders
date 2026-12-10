# app/controllers/clients_controller.rb
class ClientsController < ApplicationController
  before_action :authenticate_user!
  guard_screen :clients
  before_action :set_client, only: [:show, :edit, :update, :destroy]

  def index
    @clients = Client.order(:responsible_name)
    @order_counts = B2bOrder.where.not(client_id: nil).group(:client_id).count
    @linked_ids = (@order_counts.keys + B2bCatalog.where.not(client_id: nil).distinct.pluck(:client_id) +
                   B2bCatalogOrder.where.not(client_id: nil).distinct.pluck(:client_id) + OrderPdv.where.not(client_id: nil).distinct.pluck(:client_id)).to_set
  end

  # Com ?drawer=1 devolve só o painel lateral (pedido de atacado: ver/editar o cliente sem sair do pedido).
  def show
    return render partial: 'clients/drawer_form', locals: { client: @client } if params[:drawer].present?

    redirect_to edit_client_path(@client)
  end

  def new
    @client = Client.new
  end

  def edit; end

  def create
    @client = Client.new(client_params)
    if @client.save
      respond_to do |format|
        format.html { redirect_to clients_path, notice: 'Cliente cadastrado com sucesso.' }
        format.json { render json: { success: true, client: client_json(@client) } }
      end
    else
      respond_to do |format|
        format.html { render :new, status: :unprocessable_entity }
        format.json { render json: { success: false, errors: @client.errors.full_messages } }
      end
    end
  end

  def update
    if @client.update(client_params)
      respond_to do |format|
        format.html { redirect_to clients_path, notice: 'Cliente atualizado com sucesso.' }
        format.json { render json: { success: true, client: client_json(@client) } }
      end
    else
      respond_to do |format|
        format.html { render :edit, status: :unprocessable_entity }
        format.json { render json: { success: false, errors: @client.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  end

  # Quem já tem pedido ou catálogo fica, para não perder o histórico.
  def destroy
    if client_linked?(@client)
      redirect_to clients_path, alert: "Não dá para excluir #{@client.responsible_name}: já tem pedido ou catálogo ligado ao cadastro."
    else
      @client.destroy
      redirect_to clients_path, notice: 'Cliente removido.'
    end
  end

  def search
    query = params[:q]&.strip
    clients = if query.present?
                Client.where(
                  'LOWER(responsible_name) LIKE :q OR LOWER(business_name) LIKE :q OR registration LIKE :q',
                  q: "%#{query.downcase}%"
                ).limit(10)
              else
                Client.order(:responsible_name).limit(10)
              end

    render json: { success: true, clients: clients.map { |c| client_json(c) } }
  end

  private

  def client_linked?(client)
    [B2bOrder, B2bCatalog, B2bCatalogOrder, OrderPdv].any? { |model| model.exists?(client_id: client.id) }
  end

  def set_client
    @client = Client.find(params[:id])
  end

  def client_params
    params.require(:client).permit(
      :responsible_name, :business_name, :registration,
      :state_registration, :municipal_registration,
      :street, :neighbourhood, :number, :city, :state, :zip,
      :email, :phone, :city_ibge_code, :ie_indicator
    )
  end

  def client_json(client)
    {
      id: client.id,
      responsible_name: client.responsible_name,
      business_name: client.business_name,
      display_name: client.display_name,
      registration: client.cnpj_formatted,
      state_registration: client.state_registration,
      municipal_registration: client.municipal_registration,
      street: client.street,
      neighbourhood: client.neighbourhood,
      number: client.number,
      city: client.city,
      state: client.state,
      zip: client.zip,
      email: client.email,
      phone: client.phone
    }
  end
end