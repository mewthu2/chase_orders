class StockEntryPreviewsController < ApplicationController
  guard_screen :stock_entries, actions: { show: :edit, match_exact: :edit, link: :edit, unlink: :edit, create: :edit, confirm: :edit }
  before_action -> { head :not_acceptable unless request.format.html? }
  before_action :set_entry
  helper StockEntriesHelper

  def show
    @confirmation = @entry.confirmation
    if @confirmation
      @changes = @confirmation.product_changes.includes(:newer_entry).order(:sku)
      return render :confirmation
    end

    ActiveRecord::Associations::Preloader.new(records: [@entry], associations: { items: { catalog_link: :product } }).call
    xml = StockEntries::InvoiceXml.new(@entry)
    @preview = StockEntries::CatalogPreview.new(@entry, xml:)
    @review_issue = @preview.review_issue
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

  # Uma aba antiga do piloto nunca deve confirmar uma compra.
  def create
    redirect_to stock_entry_catalog_preview_path(@entry, anchor: 'previa'),
                alert: 'A simulação mudou. Revise os dados antes de confirmar. Nenhum produto foi alterado.'
  end

  def confirm
    unless params[:confirm_purchase] == '1'
      raise StockEntries::ConfirmPurchase::Error, 'Confirme que conferiu a compra e a atualização dos produtos.'
    end

    StockEntries::ConfirmPurchase.new(@entry, user: true_user, revision: params[:revision]).call
    redirect_to stock_entry_catalog_preview_path(@entry), status: :see_other,
                notice: "Entrada nº #{@entry.number} confirmada. Confira o histórico por produto."
  rescue StockEntries::ConfirmPurchase::Error => e
    redirect_to stock_entry_catalog_preview_path(@entry, anchor: 'previa'), alert: e.message, status: :see_other
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved, ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout => e
    Rails.logger.error("Falha ao confirmar a entrada #{@entry.id} (#{e.class})")
    redirect_to stock_entry_catalog_preview_path(@entry, anchor: 'previa'), status: :see_other,
                alert: 'Não foi possível confirmar a compra. Nenhum produto foi alterado. Confira os cadastros e tente novamente.'
  end

  private

  def set_entry
    @entry = StockEntry.find(params[:stock_entry_id])
  end

  def change_link
    @entry.with_lock do
      if @entry.confirmation
        flash[:alert] = 'Compra já confirmada. Os vínculos estão bloqueados.'
        next
      end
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
