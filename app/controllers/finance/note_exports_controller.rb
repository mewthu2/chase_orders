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
    return back(alert: 'Nenhuma nota autorizada ou cancelada com essas escolhas.') unless scope.exists?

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

  # "filtro" leva os filtros da tela; "mes", o mês inteiro sem os outros filtros; "tudo", todos os meses.
  # As empresas e os tipos marcados no painel valem para os três (nenhum marcado = todos).
  def chosen_filters
    current = params.fetch(:filters, {}).permit(*FiscalExport::FILTER_KEYS).to_h.compact_blank
    current['mes'] ||= Date.current.strftime('%Y-%m')
    base = case params[:what]
           when 'tudo' then { 'mes' => 'todos' }
           when 'mes' then current.slice('mes')
           else current
           end
    base.merge(panel_choices).compact_blank
  end

  def panel_choices
    out = {}
    out['empresa'] = (picked(:empresas) & Company.ids.map(&:to_s)).join(',') if params.key?(:empresas)
    out['tipo'] = (picked(:tipos) & Finance::AllNotes::KINDS.keys).join(',') if params.key?(:tipos)
    out
  end

  def picked(key) = Array(params[key]).map(&:to_s)

  def title_for(filters)
    period = filters['mes'] == 'todos' ? 'Todas as notas' : HoneyTable.month_label(filters['mes'])
    extra = filters.except('mes', 'empresa', 'tipo').size
    companies = Company.where(id: filters['empresa'].to_s.split(',')).order(:trade_name).map { |c| c.trade_name.presence || c.legal_name }
    kinds = Finance::AllNotes::KINDS.values_at(*filters['tipo'].to_s.split(',')).compact.map(&:first)
    [period, names(companies, 'empresas'), names(kinds, 'tipos'), ("#{extra} #{extra == 1 ? 'filtro' : 'filtros'}" if extra.positive?), (params[:danfe] == '1' ? 'XML e DANFE' : 'XML')].compact.join(' · ').truncate(255)
  end

  def names(list, unit) = list.size > 2 ? "#{list.size} #{unit}" : list.join(' e ').presence

  def back(**flash) = redirect_to(helpers.finance_return_to, **flash)
end
