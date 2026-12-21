class StockEntryPreviewsController < ApplicationController
  guard_screen :stock_entries, actions: { show: :edit, match_exact: :edit, link: :edit, unlink: :edit, create: :edit }
  before_action -> { head :not_acceptable unless request.format.html? }
  before_action :set_entry
  helper StockEntriesHelper

  def show
    load_items
    xml = StockEntries::InvoiceXml.new(@entry)
    @preview = StockEntries::CatalogPreview.new(@entry, xml:)
    @review_issue = @preview.review_issue unless @entry.simulation
    matcher = StockEntries::ProductMatcher.new(@entry, xml:)
    @codes = matcher.codes_by_position
    @suggestions = matcher.suggestions
    return if params[:item_id].blank?

    @item = @entry.items.find { |i| i.id.to_s == params[:item_id] } or raise ActiveRecord::RecordNotFound
    @results = StockEntries::ProductMatcher.search(params[:q].to_s)
  end

  def match_exact
    count = StockEntries::ProductMatcher.new(@entry).link_exact!(user: current_user)
    if count.nil?
      flash[:alert] = 'Não foi possível conferir os códigos no XML original. Vincule os itens manualmente.'
    elsif count.positive?
      flash[:notice] = count == 1 ? '1 item vinculado automaticamente pelo SKU.' : "#{count} itens vinculados automaticamente pelo SKU."
    end
    redirect_to stock_entry_catalog_preview_path(@entry), status: :see_other
  end

  def link
    change_link do |item|
      link = item.catalog_link || item.build_catalog_link
      if params[:outside] == '1'
        link.assign_attributes(product: nil, ignored_reason: params[:reason].to_s.strip, remember: false)
      else
        id = params.require(:product_id).to_s
        raise ActiveRecord::RecordNotFound unless id.match?(/\A[1-9]\d*\z/)

        product = Product.where.not(sku: [nil, '']).find(id)
        remember = params[:remember] == '1' && item.sku.present? && @entry.supplier_cnpj.present?
        link.assign_attributes(product:, ignored_reason: nil, remember:)
      end
      link.update!(user: current_user, match_kind: :manual)
    end
  rescue ActiveRecord::RecordInvalid
    redirect_to stock_entry_catalog_preview_path(@entry, item_id: params[:item_id]), alert: 'Informe o motivo com até 200 caracteres.'
  end

  def unlink
    change_link do |item|
      item.catalog_link&.update!(product: nil, ignored_reason: nil, remember: false, user: current_user, match_kind: :manual_pending)
    end
  end

  def create
    @entry.with_lock do
      load_items
      issue = StockEntries::CatalogPreview.new(@entry).review_issue
      issue ||= 'Confirme que é uma compra de fornecedor.' unless params[:purchase] == '1'
      issue ||= 'Os vínculos mudaram. Confira a prévia novamente.' unless params[:revision] == @revision
      if issue
        flash[:alert] = issue
      else
        @entry.create_simulation!(user: current_user) unless @entry.simulation
        flash[:notice] = 'Compra incluída apenas na simulação. Todos os cadastros foram preservados.'
      end
    end
    redirect_to stock_entry_catalog_preview_path(@entry, anchor: 'previa')
  end

  private

  def set_entry
    @entry = StockEntry.find(params[:stock_entry_id])
  end

  def load_items
    ActiveRecord::Associations::Preloader.new(records: [@entry], associations: { items: { catalog_link: :product } }).call
    keys = @entry.items.flat_map { |i| [i.cache_key_with_version, i.catalog_link&.cache_key_with_version, i.catalog_link&.product&.cache_key_with_version] }
    @revision = Digest::SHA256.hexdigest(keys.join(','))
  end

  def change_link
    @entry.with_lock do
      item = @entry.items.find(params[:item_id])
      if params[:version].to_s != item.catalog_link&.cache_key_with_version.to_s
        flash[:alert] = 'Este item mudou em outra aba. Confira o vínculo atualizado.'
      else
        yield item
        @entry.simulation&.destroy!
        flash[:notice] = 'Prévia atualizada. Nenhum produto foi alterado.'
      end
    end
    redirect_to stock_entry_catalog_preview_path(@entry, anchor: "linha-#{params[:item_id]}")
  end
end
