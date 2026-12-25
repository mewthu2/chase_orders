require 'test_helper'
require 'zip'

# Todas as Notas Fiscais: as notas emitidas pelo Honey, de todos os tipos, e os downloads em lote.
class FinanceAllNotesTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  def setup
    @company = company('25405327000336', 'Chase 03')
    @user = User.create!(name: 'Fin', email: 'financeiro@chasebrasil.com', password: 'password123')
    Finance::Setup.ensure_profile!
    @user.reload
  end

  def company(cnpj, name)
    Company.new(legal_name: name, trade_name: name, cnpj: cnpj, street: 'R', number: '1', neighbourhood: 'B', city: 'BH', city_ibge_code: '3106200',
                state: 'MG', zip: '30000000').tap { |c| c.save!(validate: false) }
  end

  # Nota do site (sem pedido B2B) emitida pelo Honey.
  def honey_note(id, status: :autorizada, issued_at: Time.current, xml: true, **attrs)
    FiscalNote.create!({ company: @company, number: 1000 + id, series: 4, environment: :producao, status: status, issued_at: issued_at, total_value: 50,
                         shopify_order_name: "#7#{id}", access_key: format('%044d', id) }.merge(attrs)).tap do |n|
      n.xml.attach(io: StringIO.new("<nfeProc>#{id}</nfeProc>"), filename: 'n.xml', content_type: 'application/xml') if xml
    end
  end

  def zip_of(blob_or_body)
    out = {}
    Zip::InputStream.open(StringIO.new(blob_or_body)) { |io| while (e = io.get_next_entry) do out[e.name] = io.read end }
    out
  end

  test 'a lista tem so as notas do Honey, de todos os tipos, com filtros' do
    site = honey_note(1)
    honey_note(2, shopify_order_name: nil)
    TinyNote.create!(account: '03', tiny_id: 1, number: 9, series: 1, status: 2, kind: 'site', issued_at: Time.current)
    StockEntry.create!(access_key: '9' * 44, number: 55, supplier_name: 'Fornecedor X', issued_at: Time.current, total_value: 900, company: @company)
    sign_in @user
    get wholesale_fiscal_notes_path
    assert_response :success
    assert_select "tr[data-pg-row='#{site.id}']"
    assert_select 'tr[data-pg-row]', count: 2
    assert_select '#main, body', text: /Tiny para o Honey/, count: 0

    { { tipo: 'site' } => 1, { tipo: 'outras' } => 1, { q: '71' } => 1, { empresa: @company.id } => 2, { rec: 'pago' } => 0, { status: 'cancelada' } => 0,
      { mes: 'todos' } => 2, { ost: 'enviado' } => 0, { ost: 'nao_enviado' } => 0 }.each do |filter, count|
      get wholesale_fiscal_notes_path(filter)
      assert_response :success
      assert_select 'tr[data-pg-row]', { count: count }, filter.inspect
    end
  end

  test 'o lote de tudo sai com um ZIP por mes, pasta por empresa, planilha e o que faltou' do
    now = honey_note(1)
    old = honey_note(2, issued_at: 2.months.ago)
    honey_note(3, xml: false)
    honey_note(4, status: :cancelada).cancel_xml.attach(io: StringIO.new('<ev/>'), filename: 'c.xml', content_type: 'application/xml')
    sign_in @user
    perform_enqueued_jobs(only: FiscalExportJob) { post finance_note_exports_path, params: { what: 'tudo', filters: { tipo: 'sale' } } }
    assert_redirected_to wholesale_fiscal_notes_path

    export = @user.fiscal_exports.last
    assert_equal ['pronto', 4, 4, 1], [export.status, export.total, export.done, export.missing], export.error
    files = export.files.index_by { |f| f.filename.to_s }
    this_month = Date.current.strftime('%Y-%m')
    assert_equal ["notas-fiscais-#{2.months.ago.strftime('%Y-%m')}.zip", "notas-fiscais-#{this_month}.zip"], files.keys.sort
    names = zip_of(files["notas-fiscais-#{this_month}.zip"].download)
    folder = 'Chase 03 25405327000336/XML'
    assert_includes names.keys, "#{folder}/NFe#{now.access_key}.xml"
    assert_includes names.keys, "#{folder}/NFe#{format('%044d', 4)}-cancelamento.xml"
    assert_includes names.keys, "notas-#{this_month}.xlsx"
    assert_match(/Nota 1003/, names['FALTARAM.txt'].force_encoding('UTF-8'))
    assert_includes zip_of(files.values.min_by { |f| f.filename.to_s }.download).keys, "#{folder}/NFe#{old.access_key}.xml"

    get wholesale_fiscal_notes_path
    assert_select '.fnx-file', count: 2
    delete finance_note_export_path(export)
    assert_equal 0, @user.fiscal_exports.count
  end

  test 'lote por empresa e por tipo, em qualquer periodo' do
    other = company('25405327000255', 'Chase 02')
    third = company('25405327000417', 'Chase 04')
    honey_note(1)
    theirs = honey_note(2, company: other)
    honey_note(3, company: other, issued_at: 2.months.ago)
    honey_note(4, company: other, shopify_order_name: nil)
    honey_note(5, company: third)
    sign_in @user
    get wholesale_fiscal_notes_path(empresa: other.id)
    assert_select "input[name='empresas[]'][checked][value='#{other.id}']", count: 1
    assert_select "input[name='empresas[]'][checked]", count: 1
    assert_select '.fnx-chip small', text: other.cnpj_formatted

    ask = lambda do |**params|
      @user.fiscal_exports.update_all(status: 'pronto')
      post finance_note_exports_path, params: params
      @user.fiscal_exports.last
    end
    assert_equal 2, ask.call(what: 'mes', empresas: ['', other.id]).total
    assert_equal 3, ask.call(what: 'tudo', empresas: ['', other.id]).total
    assert_equal 4, ask.call(what: 'tudo', empresas: ['', other.id, third.id]).total
    both = ask.call(what: 'tudo', empresas: ['', other.id], tipos: ['', 'site'])
    assert_equal 2, both.total
    assert_match(/Todas as notas · Chase 02 · Site · XML/, both.title)
    # O painel manda mais que o filtro da tela: desmarcar tudo leva todas as empresas.
    assert_equal 4, ask.call(what: 'filtro', filters: { empresa: other.id }, empresas: [''], tipos: ['']).total
    assert_no_difference('FiscalExport.count') { ask.call(what: 'mes', empresas: ['', third.id], tipos: ['', 'devolucao']) }

    @user.fiscal_exports.update_all(status: 'pronto')
    perform_enqueued_jobs(only: FiscalExportJob) { post finance_note_exports_path, params: { what: 'mes', empresas: ['', other.id], tipos: ['', 'site'] } }
    names = zip_of(@user.fiscal_exports.last.files.first.download).keys
    assert_equal ["Chase 02 25405327000255/XML/NFe#{theirs.access_key}.xml"], names.grep(/xml\z/)
  end

  test 'lote do mes e do filtro, um por vez, so para quem exporta e so os proprios' do
    first = honey_note(1)
    honey_note(2, shopify_order_name: nil)
    honey_note(3, issued_at: 2.months.ago)
    sign_in @user
    post finance_note_exports_path, params: { what: 'mes', filters: { tipo: 'site' } }
    assert_equal 2, @user.fiscal_exports.last.total
    assert_no_difference('FiscalExport.count') { post finance_note_exports_path, params: { what: 'filtro' } }
    @user.fiscal_exports.update_all(status: 'pronto')
    post finance_note_exports_path, params: { what: 'filtro', filters: { tipo: 'site' }, danfe: '1' }
    assert_equal [1, true], @user.fiscal_exports.last.then { |e| [e.total, e.danfe] }

    viewer = User.create!(name: 'V', email: 'v_fnx@example.com', password: 'password123')
    profile = Profile.create!(name: 'Só vê fnx')
    profile.screen_actions = { 'finance_orders' => 'V' }
    profile.save!
    viewer.profiles << profile
    sign_in viewer
    get wholesale_fiscal_notes_path
    assert_select '.fnx', count: 0
    assert_no_difference('FiscalExport.count') { post finance_note_exports_path, params: { what: 'tudo' } }
    get xml_wholesale_fiscal_note_path(first)
    assert_redirected_to root_path
  end
end
