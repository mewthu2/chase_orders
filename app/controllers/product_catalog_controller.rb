class ProductCatalogController < ApplicationController
  guard_screen :product_catalog, actions: { update: :edit }
  # A aplicação dispensa a verificação para JSON nas APIs. Aqui a sessão é a do painel.
  protect_from_forgery with: :exception, prepend: true

  def index
    @list = ProductCatalog::List.new(params)
    @columns = ProductCatalog.columns(current_user)
    @editable = screen_can?(:product_catalog, :edit)
  end

  def update
    render json: ProductCatalog::Save.new(current_user).call(catalog_params)
  rescue ActionController::ParameterMissing, ProductCatalog::Invalid => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ProductCatalog::ShopifyGateway::Error => e
    render json: { error: e.message }, status: :bad_gateway
  end

  private

  def catalog_params
    rows = params.require(:rows)
    raise ProductCatalog::Invalid, 'Seleção inválida.' unless rows.is_a?(Array) && rows.all?(ActionController::Parameters)

    rows.map do |row|
      raw = row[:changes]
      unless raw.is_a?(ActionController::Parameters) && (raw.keys - ProductCatalog::EDITABLE).empty? && raw.values.all?(String)
        raise ProductCatalog::Invalid, 'Campos de edição inválidos.'
      end
      row.permit(:id, :revision, changes: ProductCatalog::EDITABLE).to_h
    end
  end
end
