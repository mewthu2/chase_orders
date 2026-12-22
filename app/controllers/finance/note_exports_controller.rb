# Downloads em lote de Todas as Notas Fiscais: pedir, acompanhar (a lista se atualiza sozinha) e apagar.
class Finance::NoteExportsController < ApplicationController
  guard_screen :finance_orders, actions: { index: :export, create: :export, destroy: :export }

  # Só o pedaço da lista, que a tela busca enquanto algum lote está sendo montado.
  def index
    render partial: 'finance/note_exports/list', locals: { exports: own.with_attached_files.recent.limit(5) }
  end

  def create
    return back(alert: 'Já tem um lote seu sendo montado. Espere terminar para pedir outro.') if own.running.exists?

    filters = chosen_filters
    scope = Finance::AllNotes.filtered(filters).where(status: Finance::AllNotes::ZIP_STATUSES)
    return back(alert: 'Nenhuma nota autorizada ou cancelada nesse período.') unless scope.exists?

    export = own.create!(title: title_for(filters), filters: filters, danfe: params[:danfe] == '1', total: scope.count)
    FiscalExportJob.perform_later(export.id)
    back(notice: "Montando o lote \"#{export.title}\". Os arquivos aparecem em Baixar em lote quando ficarem prontos.")
  end

  def destroy
    export = own.find(params[:id])
    return back(alert: 'Este lote ainda está sendo montado.') if export.running? && export.updated_at > 1.hour.ago

    export.destroy!
    back(notice: 'Lote apagado.')
  end

  private

  def own = current_user.fiscal_exports

  # "filtro" leva os filtros da tela; "mes", o mês inteiro sem os outros filtros; "tudo", todas as notas.
  def chosen_filters
    current = params.fetch(:filters, {}).permit(*FiscalExport::FILTER_KEYS).to_h.compact_blank
    current['mes'] ||= Date.current.strftime('%Y-%m')
    case params[:what]
    when 'tudo' then { 'mes' => 'todos' }
    when 'mes' then current.slice('mes')
    else current
    end
  end

  def title_for(filters)
    period = filters['mes'] == 'todos' ? 'Todas as notas' : HoneyTable.month_label(filters['mes'])
    extra = filters.except('mes').size
    [period, ("#{extra} #{extra == 1 ? 'filtro' : 'filtros'}" if extra.positive?), (params[:danfe] == '1' ? 'XML e DANFE' : 'XML')].compact.join(' · ')
  end

  def back(**flash) = redirect_to(helpers.finance_return_to, **flash)
end
