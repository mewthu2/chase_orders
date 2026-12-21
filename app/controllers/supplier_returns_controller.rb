# O id do painel é sempre o da nota de entrada. Uma compra admite várias devoluções parciais.
class SupplierReturnsController < ApplicationController
  guard_screen :supplier_returns, actions: { transmit: :execute, xml: :export, danfe: :export }
  before_action -> { head :not_acceptable unless request.format.html? }
  before_action :set_entry, except: :index
  before_action :set_return, only: %i[destroy transmit xml danfe]
  helper StockEntriesHelper, StockEntryPreviewsHelper, FiscalNotesHelper

  def index
    @entries = SupplierReturn.entries.preload(supplier_returns: :fiscal_note).recent
  end

  def show
    @balance = StockEntries::ReturnBalance.new(@entry)
    @items = @entry.items.preload(catalog_link: :product).index_by { |item| item.id.to_s }
    @quantities ||= {}
    @blocked = if @items.values.none? { |i| @balance.available(i).positive? }
                 'Não há saldo disponível neste ambiente. Confira as devoluções abaixo.'
               elsif @balance.natures.empty?
                 'Vincule à 0002 uma natureza ativa com finalidade Devolução em Empresas → Naturezas de operação.'
               elsif !@entry.company.ready_to_issue?
                 'Confira a situação e o certificado da empresa 0002 antes de gerar.'
               elsif !StockEntries::InvoiceXml.new(@entry).authorized_normal?
                 'Confira o XML de produção e o protocolo de autorização da entrada.'
               end
  end

  def create
    @quantities = params[:quantities].is_a?(ActionController::Parameters) ? params.permit(quantities: {})[:quantities].to_h : {}
    note = Nfe::SupplierReturnGenerator.call(entry: @entry, user: current_user, nature_id: params[:nature_id],
      reason: params[:reason], detail: params[:detail], freight_mode: params[:freight_mode],
      quantities: @quantities, revision: params[:revision])
    back_to_entry(notice: "Rascunho nº #{note.number} gerado. Confira os itens e o DANFE antes de emitir.")
  rescue Nfe::SupplierReturnGenerator::Error => e
    flash.now[:alert] = e.message
    @entry.reload
    show
    @quantities.clear if params[:revision] != @balance.revision
    render :show, status: :unprocessable_entity
  end

  def destroy
    @entry.with_lock do
      @note.lock!
      return back_to_entry(alert: 'Só é possível descartar um rascunho.') unless @note.rascunho?

      @note.discard!
    end
    back_to_entry(notice: 'Rascunho descartado. O saldo foi liberado.')
  end

  def transmit
    note = @record.submit!(consult: params[:consult] == '1')
    if note.autorizada?
      back_to_entry(notice: "NF-e nº #{note.number} autorizada em #{note.environment_label}.")
    else
      back_to_entry(alert: "NF-e nº #{note.number} · #{note.status_label}. #{note.error_message || note.sefaz_message}")
    end
  rescue Nfe::Transmitter::Error => e
    back_to_entry(alert: e.message)
  end

  def xml
    send_data @note.xml.download, filename: @note.xml.filename.to_s, type: 'application/xml', disposition: 'attachment'
  end

  def danfe
    pdf = Nfe::Danfe.new(@note.xml.download, cancelled: @note.cancelada?)
    send_data pdf.render, filename: pdf.filename, type: 'application/pdf', disposition: 'attachment'
  end

  private

  def set_entry
    @entry = SupplierReturn.entries.find(params[:id])
  end

  def set_return
    @record = @entry.supplier_returns.find_by!(fiscal_note_id: params[:note_id])
    @note = @record.fiscal_note
    back_to_entry(alert: 'A nota não tem XML.') if %w[xml danfe].include?(action_name) && !@note.xml_available?
  end

  def back_to_entry(**messages)
    redirect_to supplier_return_path(@entry, anchor: 'historico'), status: :see_other, **messages
  end
end
