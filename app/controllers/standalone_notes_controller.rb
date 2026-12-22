# Adm › Notas Fiscais avulsas: NF-e sem pedido de origem. A pessoa escolhe a empresa emissora, o destino (empresa da
# Chase ou outro) e a natureza; na devolução a fornecedor, a chave da nota de entrada é obrigatória. Gera um rascunho
# (Nfe::StandaloneGenerator); emitir, cancelar e corrigir por carta ficam na tela da nota (FiscalNotesController).
class StandaloneNotesController < ApplicationController
  guard_screen :fiscal_notes, actions: { destroy: :create, entry: :create, products: :create, recipients: :create, zip: :create }

  def index
    @scope = FiscalNote.where(standalone: true).includes(:company, :nature, :xml_attachment).recent
    @companies = Company.order(:legal_name)
  end

  # Com ?de=ID abre preenchida com uma nota avulsa anterior: para corrigir, substituir a cancelada ou copiar.
  def new
    @source = FiscalNote.where(standalone: true).find_by(id: params[:de])
    @form = @source ? form_from(@source) : {}
    load_form
  end

  def create
    @source = FiscalNote.where(standalone: true).find_by(id: params[:replaces_id])
    @form = note_params.to_h.deep_symbolize_keys
    company = Company.ready_to_issue.find_by(id: @form[:company_id])
    nature = company&.available_natures&.active&.find_by(id: @form[:operation_nature_id])
    note = Nfe::StandaloneGenerator.call(company: company, nature: nature, form: @form, replaces: @source, user: current_user)
    LogService.create_log(user: true_user, resource_type: 'fiscal_note', action_type: 'create_standalone', resource_id: note.id,
                          resource_name: "NF-e #{note.number}/#{note.series}",
                          details: { destino: note.recipient_name, natureza: note.operation_nature, valor: note.total_value.to_s }, request: request)
    redirect_to fiscal_note_path(note), notice: "NF-e nº #{note.number} gerada e não emitida. Confira o DANFE e clique em Emitir na SEFAZ."
  rescue Nfe::StandaloneGenerator::Error => e
    load_form
    flash.now[:alert] = e.message
    render :new, status: :unprocessable_entity
  end

  # Exclui a nota que ainda não vale na SEFAZ e devolve o número dela.
  def destroy
    note = FiscalNote.where(standalone: true).find(params[:id])
    return redirect_to(fiscal_note_path(note), alert: note.undeletable_reason) if note.undeletable_reason

    note.discard!
    LogService.create_log(user: true_user, resource_type: 'fiscal_note', action_type: 'discard', resource_id: note.id,
                          resource_name: "NF-e #{note.number}/#{note.series}", details: { destino: note.recipient_name }, request: request)
    redirect_to standalone_notes_path, notice: "NF-e nº #{note.number} excluída."
  end

  # A nota de entrada da chave: fornecedor e produtos, com o que ainda dá para devolver.
  def entry
    key = Nfe::Cnpj.digits(params[:chave])
    return render json: { status: 'invalid', message: 'A chave precisa ter 44 números e ser de uma NF-e.' } unless Nfe::SupplierReturn.valid_key?(key)

    found = Nfe::SupplierReturn.find(key)
    return render json: { status: 'missing', issuer: key[6, 14], number: key[25, 9].to_i } unless found

    company = Company.find_by(id: params[:empresa])
    lines = found.lines(environment: company&.environment || 'producao', except: FiscalNote.find_by(id: params[:replaces_id]))
    render json: { status: 'found', number: found.entry.number, company_id: found.entry.company_id, company: found.entry.company&.selection_label,
                   issued_at: found.entry.issued_at&.in_time_zone&.strftime('%d/%m/%Y'), recipient: found.recipient,
                   blocked: found.unsupported_tax, items: lines.map { |line| line_json(line) } }
  rescue Nfe::SupplierReturn::Error => e
    render json: { status: 'invalid', message: e.message }
  end

  # Busca por SKU ou nome (query) ou, na lista colada, pelos SKUs exatos (skus).
  def products
    scope = if params[:skus].present?
              Product.where(sku: params[:skus].to_s.split("\n").map(&:strip).compact_blank.first(200))
            else
              words = params[:query].to_s.downcase.split.first(6)
              words.reduce(words.any? ? Product.limit(12) : Product.none) do |found, word|
                found.where('LOWER(sku) LIKE :q OR LOWER(shopify_product_name) LIKE :q', q: "%#{Product.sanitize_sql_like(word)}%")
              end
            end
    render json: { products: scope.map { |p|
      { sku: p.sku, name: p.shopify_product_name.presence || p.sku, image_url: p.image_url, ncm: p.ncm, unit: p.commercial_unit,
        price: p.price.to_f, cost: p.cost.to_f }
    } }
  end

  # Clientes do atacado e destinatários digitados em notas avulsas anteriores.
  def recipients
    query = params[:query].to_s.strip.downcase
    return render json: { recipients: [] } if query.length < 2

    like = "%#{ActiveRecord::Base.sanitize_sql_like(query)}%"
    clients = Client.where('LOWER(responsible_name) LIKE :q OR LOWER(business_name) LIKE :q OR registration LIKE :q', q: like).limit(8).map { |c| client_json(c) }
    typed = FiscalNote.where(standalone: true).where('LOWER(recipient_name) LIKE ?', like).order(id: :desc).limit(20)
                      .filter_map { |n| n.standalone_data.to_h['recipient'].presence if n.standalone_data.to_h['recipient_mode'] == 'outro' }
    all = (clients.map(&:stringify_keys) + typed).select { |r| r['name'].present? }
    render json: { recipients: all.uniq { |r| Nfe::Cnpj.digits(r['document']) }.first(10) }
  end

  def zip
    render json: Nfe::Ibge.lookup(params[:cep]) || {}
  end

  private

  def note_params
    params.permit(:company_id, :operation_nature_id, :reference_key, :recipient_mode, :recipient_company_id, :freight_mode,
                  :payment_method, :additional_info, recipient: Nfe::StandaloneGenerator::RECIPIENT_FIELDS,
                                                     items: Nfe::StandaloneGenerator::ITEM_FIELDS)
  end

  def form_from(note)
    note.standalone_data.to_h.deep_symbolize_keys.merge(company_id: note.company_id, operation_nature_id: note.operation_nature_id,
                                                         reference_key: note.reference_key)
  end

  def load_form
    # A nota que o envio substitui: a cancelada (e a copiada) não é reaproveitada, só serve de modelo.
    @replaces = @source if @source&.standalone_editable?
    @form[:items] = @form[:items].values if @form[:items].is_a?(Hash)
    @issuers = Company.ready_to_issue.order(:trade_name).to_a
    @destinations = Company.active.order(:trade_name).to_a
    @natures = @issuers.to_h do |company|
      [company.id, Nfe::StandaloneGenerator.natures_for(company).map { |n|
        { id: n.id, label: "#{n.description} · CFOP #{n.cfop}", kind: n.kind, return: n.purpose == Nfe::StandaloneGenerator::RETURN_PURPOSE }
      }]
    end
  end

  def line_json(line)
    line.slice(:position, :description, :ncm, :unit).merge(
      sku: line[:code], quantity: line[:quantity].to_f, available: line[:available].to_f, unit_price: line[:unit_price].to_f,
      net_price: line[:quantity].positive? ? ((line[:quantity] * line[:unit_price] - line[:discount] + line[:freight]) / line[:quantity]).to_f : 0
    )
  end

  def client_json(client)
    { name: client.display_name, document: client.registration, ie_indicator: client.ie_indicator, state_registration: client.state_registration,
      street: client.street, number: client.number, neighbourhood: client.neighbourhood, city: client.city, state: client.state,
      zip: client.zip, city_ibge_code: client.city_ibge_code, phone: client.phone, email: client.email }
  end
end
