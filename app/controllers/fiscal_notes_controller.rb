class FiscalNotesController < ApplicationController
  guard_screen :fiscal_notes, actions: { create_from_shopify: :create, cancel: :destroy, regenerate: :create, correct: :edit,
                                         update_next_number: :edit,
                                         correction_xml: :export, correction_pdf: :export }
  before_action :admin_only!, only: :update_next_number
  before_action :set_note, only: [:show, :xml, :danfe, :transmit, :consult, :cancel, :cancel_xml, :regenerate,
                                  :correct, :correction_xml, :correction_pdf]
  before_action :set_correction, only: [:correction_xml, :correction_pdf]
  before_action :set_order, only: [:new, :create]

  def index
    @scope = FiscalNote.includes(:company, :order, { b2b_order: %i[client transfer_location] }, :nature, :xml_attachment, :corrections,
                                 supplier_return: :stock_entry,
                                 internal_transfer_shipment: [:origin_location, { internal_transfer: :destination_location }]).recent
    @companies = Company.order(:legal_name)
  end

  def show; end

  # A rejeição 539 mantém a nota original. O próximo gerador que reservar um número usa o novo contador.
  def update_next_number
    company = Company.find(params[:company_id])
    company.with_lock do
      previous = company.current_nfe_number
      unless company.active? && company.environment == params[:environment] &&
             company.nfe_series.to_s == params[:series].to_s && previous.to_s == params[:current_number].to_s
        next redirect_to fiscal_notes_path, alert: 'Os dados mudaram. Confira a empresa, o ambiente, a série e a numeração antes de salvar.'
      end

      if company.change_next_nfe_number(params[:next_number])
        LogService.create_log(user: true_user, resource_type: 'company', resource_id: company.id,
                              resource_name: company.legal_name, action_type: 'update_next_nfe_number',
                              details: { environment: company.environment, series: company.nfe_series },
                              old_values: { number: previous }, new_values: { number: company.current_nfe_number }, request: request)
        redirect_to fiscal_notes_path(anchor: "empresa-#{company.id}"),
                    notice: "Próxima NF-e de #{company.legal_name} (#{company.environment_label}, série #{company.nfe_series}) " \
                            "alterada de #{previous} para #{company.current_nfe_number}. Nenhuma nota foi emitida."
      else
        redirect_to fiscal_notes_path(ajustar: company.id, anchor: "empresa-#{company.id}"), alert: company.errors.full_messages.to_sentence
      end
    end
  end

  # A nota do pedido B2B agora fica na aba Nota fiscal da edição do pedido (homologação e produção).
  def new
    path = { 'sale' => :edit_b2b_order_path, 'stock_transfer' => :edit_stock_transfer_path, 'b2c_transfer' => :edit_b2c_transfer_path }[@order.kind]
    redirect_to send(path, @order, tab: 'nota')
  end

  def create
    company, nature = chosen_company_and_nature
    return render_new_with_alert('Escolha a empresa e a natureza de operação da nota.') unless company && nature

    note = Nfe::Generator.call(order: @order, company: company, nature: nature)
    redirect_to fiscal_note_path(note), notice: 'Nota fiscal gerada e assinada. Confira e transmita à SEFAZ.'
  rescue Nfe::Generator::Error => e
    render_new_with_alert(e.message)
  end

  # Escolha do pedido da Shopify: busca pelo número e mostra o destinatário para conferir antes de emitir.
  def shopify
    load_shopify_page_data
    return if params[:order].blank?

    @shopify_order = Nfe::ShopifyOrder.find(params[:order])
    @recipient = @shopify_order.recipient
    @payment = @shopify_order.payment
  rescue Nfe::ShopifyOrder::NotFound => e
    flash.now[:alert] = e.message
  end

  def create_from_shopify
    @shopify_order = Nfe::ShopifyOrder.find(params[:shopify_order_id])
    @recipient = recipient_params.to_h.symbolize_keys
    @payment = payment_params.to_h.symbolize_keys
    company, nature = chosen_company_and_nature
    return render_shopify_with_alert('Escolha a empresa e a natureza de operação da nota.') unless company && nature

    note = Nfe::ShopifyGenerator.call(company: company, nature: nature, shopify_order: @shopify_order, recipient: @recipient,
                                      payment: @payment, freight_mode: params[:freight_mode].presence || '0')
    # "Só gerar": fica em rascunho para conferir o DANFE e o XML; emite depois pela tela da nota.
    if params[:draft].present?
      note.update!(status: :rascunho)
      return redirect_to fiscal_note_path(note), notice: draft_notice(note)
    end

    Nfe::Transmitter.call(note)
    redirect_to fiscal_note_path(note), transmission_flash(note)
  rescue Nfe::ShopifyOrder::NotFound, Nfe::ShopifyGenerator::Error, Nfe::Transmitter::Error => e
    render_shopify_with_alert(e.message)
  end

  # Assinada: envia. Rascunho (gerada para conferir): é o "Emitir na SEFAZ".
  def transmit
    return redirect_to(fiscal_note_path(@fiscal_note), alert: @fiscal_note.company.production_block_message) if @fiscal_note.production_blocked?

    if (record = @fiscal_note.supplier_return)
      @fiscal_note = record.submit!
    else
      @fiscal_note.assinada! if @fiscal_note.emittable?
      Nfe::Transmitter.call(@fiscal_note)
    end
    redirect_to fiscal_note_path(@fiscal_note), transmission_flash(@fiscal_note)
  rescue Nfe::Transmitter::Error => e
    redirect_to fiscal_note_path(@fiscal_note), alert: e.message
  end

  def consult
    if (record = @fiscal_note.supplier_return)
      @fiscal_note = record.submit!(consult: true)
    else
      Nfe::Transmitter.call(@fiscal_note, consult: true)
    end
    redirect_to fiscal_note_path(@fiscal_note), transmission_flash(@fiscal_note)
  rescue Nfe::Transmitter::Error => e
    redirect_to fiscal_note_path(@fiscal_note), alert: e.message
  end

  # Cancela na SEFAZ (evento 110111) com o motivo digitado. A nota de um pedido volta a liberar a emissão
  # de outra (a cancelada deixa de ser ativa), mas o número dela não é reaproveitado.
  def cancel
    Nfe::Canceller.call(@fiscal_note, reason: params[:reason], user: current_user)
    LogService.create_log(user: current_user, resource_type: 'fiscal_note', action_type: 'cancel',
                          resource_name: "NF-e #{@fiscal_note.number}/#{@fiscal_note.series}", resource_id: @fiscal_note.id,
                          details: { reason: @fiscal_note.cancel_reason, protocol: @fiscal_note.cancel_protocol }, request: request)
    redirect_to fiscal_note_path(@fiscal_note), notice: "NF-e nº #{@fiscal_note.number} cancelada na SEFAZ (protocolo #{@fiscal_note.cancel_protocol})."
  rescue Nfe::Canceller::Error => e
    redirect_to fiscal_note_path(@fiscal_note, cancelar: 1), alert: e.message
  end

  # Depois do cancelamento: gera (sem emitir) a nota que substitui a cancelada. Pedido da Shopify volta para a
  # tela de emissão dele, que tem o "Só gerar".
  def regenerate
    if @fiscal_note.cancelada? && @fiscal_note.order_id.present? && @fiscal_note.shopify_order_name.present?
      return redirect_to shopify_fiscal_notes_path(order: @fiscal_note.shopify_order_name),
                         notice: 'Confira os dados do pedido e use "Só gerar" para criar a nota sem emitir.'
    end

    draft = Nfe::Regenerator.call(@fiscal_note)
    redirect_to fiscal_note_path(draft), notice: draft_notice(draft)
  rescue Nfe::Regenerator::Error => e
    redirect_to fiscal_note_path(@fiscal_note), alert: e.message
  end

  # Carta de correção (evento 110110) com o texto digitado. Cada carta nova substitui as anteriores na SEFAZ.
  def correct
    correction = Nfe::CorrectionLetter.call(@fiscal_note, text: params[:correction], user: current_user)
    LogService.create_log(user: current_user, resource_type: 'fiscal_note', action_type: 'correction_letter',
                          resource_name: "NF-e #{@fiscal_note.number}/#{@fiscal_note.series}", resource_id: @fiscal_note.id,
                          details: { sequence: correction.sequence, correction: correction.correction, protocol: correction.protocol },
                          request: request)
    redirect_to fiscal_note_path(@fiscal_note, anchor: 'correcao'),
                notice: "Carta de correção nº #{correction.sequence} registrada na SEFAZ (protocolo #{correction.protocol})."
  rescue Nfe::CorrectionLetter::Error => e
    # O texto volta para o formulário: a carta recusada não se perde.
    flash[:correction_draft] = params[:correction].to_s.first(1000)
    redirect_to fiscal_note_path(@fiscal_note, corrigir: 1, anchor: 'correcao'), alert: e.message
  end

  def correction_xml
    return redirect_to(fiscal_note_path(@fiscal_note), alert: 'Esta carta de correção não tem XML.') unless @correction.xml.attached?

    send_data @correction.xml.download, filename: @correction.xml.filename.to_s, type: 'application/xml', disposition: 'attachment'
  end

  def correction_pdf
    return redirect_to(fiscal_note_path(@fiscal_note), alert: 'Esta carta de correção não tem XML.') unless @correction.xml.attached?

    pdf = Nfe::CorrectionLetterPdf.new(@correction.xml.download, (@fiscal_note.xml.download if @fiscal_note.xml_available?))
    send_data pdf.render, filename: pdf.filename, type: 'application/pdf', disposition: 'attachment'
  end

  def cancel_xml
    unless @fiscal_note.cancel_xml.attached?
      redirect_to fiscal_note_path(@fiscal_note), alert: 'Esta nota não tem evento de cancelamento.'
      return
    end

    send_data @fiscal_note.cancel_xml.download, filename: @fiscal_note.cancel_xml.filename.to_s, type: 'application/xml', disposition: 'attachment'
  end

  def xml
    unless @fiscal_note.xml_available?
      redirect_to fiscal_note_path(@fiscal_note), alert: 'Esta nota ainda não tem XML gerado.'
      return
    end

    send_data @fiscal_note.xml.download,
              filename: "NFe#{@fiscal_note.access_key}.xml",
              type: 'application/xml',
              disposition: 'attachment'
  end

  def danfe
    unless @fiscal_note.xml_available?
      redirect_to fiscal_note_path(@fiscal_note), alert: 'Esta nota ainda não tem XML gerado.'
      return
    end

    danfe = Nfe::Danfe.new(@fiscal_note.xml.download, cancelled: @fiscal_note.cancelada?)
    send_data danfe.render, filename: danfe.filename, type: 'application/pdf', disposition: 'attachment'
  end

  private

  def draft_notice(note)
    "NF-e nº #{note.number} gerada e não emitida. Confira o DANFE e o XML e clique em Emitir na SEFAZ."
  end

  def set_note
    @fiscal_note = FiscalNote.find(params[:id])
  end

  def set_correction
    @correction = @fiscal_note.corrections.find(params[:correction_id])
  end

  def set_order
    @order = B2bOrder.find(params[:b2b_order_id])
  end

  # "empresa:natureza" escolhido na lista agrupada por empresa (só naturezas vinculadas a ela).
  def chosen_company_and_nature
    company_id, nature_id = params[:emission].to_s.split(':')
    company = Company.ready_to_issue.find_by(id: company_id)
    nature = company&.available_natures&.active&.find_by(id: nature_id)
    [company, nature]
  end

  # Lista para o select: [[empresa, [[natureza, "empresa:natureza"], ...]], ...] e a opção sugerida.
  def emission_choices(companies, kind)
    default = nil
    groups = companies.map do |c|
      natures = c.available_natures.active.ordered.to_a
      pick = natures.select { |n| n.kind == kind.to_s }.max_by { |n| n.default_for_kind? ? 1 : 0 }
      default ||= "#{c.id}:#{pick.id}" if pick
      label = "#{c.selection_label} (#{c.environment_label.downcase})"
      [label, natures.map { |n| ["#{n.description} · #{n.kind_label} · CFOP #{n.cfop} · ICMS #{n.icms_situation}", "#{c.id}:#{n.id}"] }]
    end
    [groups.reject { |_, list| list.empty? }, params[:emission].presence || default]
  end

  def load_new_page_data
    @companies = Company.ready_to_issue.order(:legal_name)
    @choices, @choice = emission_choices(@companies, @order.sale? ? :sale : :transfer)
    @active_note = FiscalNote.principal.active_statuses.find_by(b2b_order_id: @order.id)
  end

  def load_shopify_page_data
    @companies = Company.ready_to_issue.order(:legal_name)
    @choices, @choice = emission_choices(@companies, :sale)
    # Com um pedido aberto a lista de recentes não aparece: nem consulta.
    @recent_orders = params[:order].present? ? Order.none : recent_site_orders
  end

  # Pedidos do site (o checkout grava o CPF em additional_cpf_cnpj) dos últimos dias que ainda não têm nota ativa.
  def recent_site_orders
    # Notas de homologação não tiram o pedido da lista: ele ainda precisa da nota real.
    with_note = FiscalNote.producao.where(status: FiscalNote::ACTIVE_STATUSES + ['erro']).where.not(order_id: nil).select(:order_id)
    # Pedidos do site têm o CPF nos atributos do checkout; o filtro roda no banco para não carregar centenas de pedidos.
    Order.includes(:customer).where(shopify_creation_date: 10.days.ago..).where.not(id: with_note)
         .where("JSON_SEARCH(orders.note_attributes, 'one', 'additional_cpf_cnpj', NULL, '$[*].name') IS NOT NULL")
         .order(shopify_creation_date: :desc).limit(40)
  end

  def recipient_params
    params.require(:recipient).permit(*Nfe::ShopifyGenerator::RECIPIENT_FIELDS)
  end

  def payment_params
    params.require(:payment).permit(:method, :installments, :description)
  end

  def transmission_flash(note)
    case note.status
    when 'autorizada' then { notice: "Nota #{note.number} autorizada pela SEFAZ (#{note.environment_label.downcase})." }
    when 'assinada' then { notice: 'A SEFAZ não conhece esta nota: ela pode ser transmitida.' }
    else { alert: note.error_message.presence || "Nota #{note.status_label.downcase}." }
    end
  end

  def render_shopify_with_alert(message)
    load_shopify_page_data
    flash.now[:alert] = message
    render :shopify, status: :unprocessable_entity
  end

  def render_new_with_alert(message)
    load_new_page_data
    flash.now[:alert] = message
    render :new, status: :unprocessable_entity
  end
end
