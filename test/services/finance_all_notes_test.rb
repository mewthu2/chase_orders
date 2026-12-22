require 'test_helper'
require 'zip'
require 'webmock/minitest'

# Todas as Notas Fiscais: a consulta única (Honey, Tiny e entradas), a busca no Tiny e os downloads em lote.
class FinanceAllNotesTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  SEARCH = 'https://tiny.test/pesquisa'.freeze
  XML = 'https://tiny.test/xml'.freeze
  KEY = "31#{'1' * 42}".freeze

  def setup
    @env = { 'NOTAS_FISCAIS_PESQUISA' => SEARCH, 'OBTER_XML_NOTA_FISCAL' => XML, 'TOKEN_TINY3_PRODUCTION' => 't3', 'TOKEN_TINY2_PRODUCTION' => 't2' }
    @old_env = @env.keys.index_with { |k| ENV[k] }
    ENV.update(@env)
    @company = company('25405327000336', 'Chase 03')
    company('25405327000255', 'Chase 02')
    @user = User.create!(name: 'Fin', email: 'financeiro@chasebrasil.com', password: 'password123')
    Finance::Setup.ensure_profile!
    @user.reload
  end

  def teardown = @old_env&.each { |k, v| ENV[k] = v }

  def company(cnpj, name)
    Company.new(legal_name: name, trade_name: name, cnpj: cnpj, street: 'R', number: '1', neighbourhood: 'B', city: 'BH', city_ibge_code: '3106200',
                state: 'MG', zip: '30000000').tap { |c| c.save!(validate: false) }
  end

  def nfe(key: KEY, cfop: '5102', fin: '1', issuer: '25405327000336')
    '<nfeProc xmlns="http://www.portalfiscal.inf.br/nfe" versao="4.00"><NFe><infNFe Id="NFe' + key + '"><ide><natOp>Venda Online</natOp>' \
      "<dhEmi>#{Time.current.iso8601}</dhEmi><tpNF>1</tpNF><finNFe>#{fin}</finNFe></ide><emit><CNPJ>#{issuer}</CNPJ></emit>" \
      "<det nItem=\"1\"><prod><CFOP>#{cfop}</CFOP></prod></det><pag><detPag><tPag>17</tPag></detPag></pag></infNFe></NFe>" \
      '<protNFe><infProt><nProt>131</nProt></infProt></protNFe></nfeProc>'
  end

  def tiny_note(id = 1, status: :autorizada, issued_at: Time.current, xml: nfe, **attrs)
    TinyNote.create!({ account: '03', tiny_id: id, company: @company, number: 1000 + id, series: 1, status: status, kind: 'site', customer_name: 'Maria Cliente',
                       order_number: "7#{id}", access_key: format('%044d', id), total_value: 50, issued_at: issued_at, xml_state: xml ? 'ok' : 'pendente' }.merge(attrs)).tap do |n|
      n.xml.attach(io: StringIO.new(xml), filename: 'n.xml', content_type: 'application/xml') if xml
    end
  end

  def entry(key: '9' * 44)
    StockEntry.create!(access_key: key, number: 55, series: 1, supplier_name: 'Fornecedor X', issued_at: Time.current, total_value: 900, company: @company).tap do |e|
      e.xml.attach(io: StringIO.new(nfe), filename: 'e.xml', content_type: 'application/xml')
    end
  end

  def zip_of(blob_or_body)
    out = {}
    Zip::InputStream.open(StringIO.new(blob_or_body)) { |io| while (e = io.get_next_entry) do out[e.name] = io.read end }
    out
  end

  def stub_list(account_token, notes)
    stub_request(:get, SEARCH).with(query: hash_including('token' => account_token)).to_return do |req|
      month = req.uri.query_values['dataInicial']
      list = month == Date.current.beginning_of_month.strftime('%d/%m/%Y') ? notes : []
      body = list.any? ? { status: 'OK', numero_paginas: 1, notas_fiscais: list.map { |n| { nota_fiscal: n } } } : { status: 'Erro', codigo_erro: 20, erros: [{ erro: 'A consulta não retornou registros' }] }
      { status: 200, body: { retorno: body }.to_json }
    end
  end

  def listed(id, situacao: '6', **extra)
    { id: id.to_s, tipo: 'S', serie: '1', numero: "00#{id}", numero_ecommerce: "7#{id}", data_emissao: Date.current.strftime('%d/%m/%Y'), nome: 'Maria',
      valor: '80.50', situacao: situacao, chave_acesso: KEY }.merge(extra)
  end

  test 'a lista junta Honey, Tiny e entradas, filtra por tipo, origem e cliente e nao repete a mesma chave' do
    tiny = tiny_note
    ent = entry
    repeated = tiny_note(2, access_key: ent.access_key)
    FiscalNote.create!(company: @company, number: 9, series: 4, environment: :producao, status: :autorizada, issued_at: Time.current, shopify_order_name: '#80', total_value: 10)
    sign_in @user
    get wholesale_fiscal_notes_path
    assert_response :success
    assert_select "tr[data-pg-row='t#{tiny.id}']"
    assert_select "tr[data-pg-row='e#{ent.id}']"
    assert_select "tr[data-pg-row='t#{repeated.id}']", count: 0
    assert_select 'tr[data-pg-row]', count: 3

    { { tipo: 'site' } => 2, { tipo: 'compra' } => 1, { origem: 'tiny' } => 1, { q: 'maria' } => 1, { q: 'Fornecedor' } => 1, { empresa: @company.id } => 3, { rec: 'pago' } => 0,
      { status: 'cancelada' } => 0, { mes: 'todos' } => 3, { ost: 'enviado' } => 0, { ost: 'nao_enviado' } => 0 }.each do |filter, count|
      get wholesale_fiscal_notes_path(filter)
      assert_response :success
      assert_select 'tr[data-pg-row]', { count: count }, filter.inspect
    end
  end

  test 'XML, planilha e ZIP das selecionadas aceitam nota do Tiny e de entrada' do
    tiny = tiny_note
    ent = entry
    tiny_note(3)
    sign_in @user
    get xml_wholesale_fiscal_note_path("t#{tiny.id}")
    assert_equal nfe.first(40), response.body.first(40)
    get xmls_wholesale_fiscal_notes_path(ids: ["t#{tiny.id}", "e#{ent.id}"])
    assert_equal ["NFe#{ent.access_key}.xml", "NFe#{tiny.access_key}.xml"].sort, zip_of(response.body).keys.sort
    get export_wholesale_fiscal_notes_path
    assert_response :success
    get xml_wholesale_fiscal_note_path('x1')
    assert_response :not_found
  end

  test 'a busca no Tiny guarda nota, XML e cancelamento, classifica e nao repete' do
    stub_list('t3', [listed(1), listed(2, situacao: '3', chave_acesso: '2' * 44), listed(3, situacao: '1')])
    stub_list('t2', [listed(4, situacao: '8', tipo: 'E', chave_acesso: '4' * 44)])
    stub_request(:get, XML).with(query: hash_including('id' => '1')).to_return(status: 200, body: "<retorno><status>OK</status><xml_nfe>#{nfe}</xml_nfe></retorno>")
    stub_request(:get, XML).with(query: hash_including('id' => '2'))
                           .to_return(status: 200, body: "<retorno><xml_nfe>#{nfe(key: '2' * 44, cfop: '1202', fin: '4')}</xml_nfe><xml_cancelamento><procEventoNFe/></xml_cancelamento></retorno>")
    assert Finance::TinyNotesSync.due?
    Finance::TinyNotesSync.new(pause: 0).call

    assert_equal 3, TinyNote.count
    first = TinyNote.find_by(tiny_id: 1)
    assert_equal ['site', 'ok', 'autorizada', '5102', '17', '131', @company.id], [first.kind, first.xml_state, first.status, first.cfop_summary, first.payment_method, first.protocol, first.company_id]
    assert_includes first.xml.download, nfe
    second = TinyNote.find_by(tiny_id: 2)
    assert_equal %w[devolucao cancelada], [second.kind, second.status]
    assert_equal '<procEventoNFe/>', second.cancel_xml.download
    assert_equal %w[compra sem_xml], TinyNote.find_by(tiny_id: 4).then { |n| [n.kind, n.xml_state] }
    assert_not Finance::TinyNotesSync.due?

    # Cancelada depois: relê a nota com o evento.
    TinyNoteMonth.update_all(listed_at: 2.hours.ago)
    stub_list('t3', [listed(1, situacao: '3')])
    stub_request(:get, XML).with(query: hash_including('id' => '1')).to_return(status: 200, body: "<retorno><xml_nfe>#{nfe}</xml_nfe><xml_cancelamento><ev/></xml_cancelamento></retorno>")
    Finance::TinyNotesSync.new(pause: 0).call
    assert first.reload.cancelada?
    assert first.cancel_xml.attached?
  end

  test 'conta bloqueada no Tiny avisa a equipe e nao segura a outra' do
    stub_list('t3', [listed(1)])
    stub_request(:get, SEARCH).with(query: hash_including('token' => 't2')).to_return(status: 200, body: { retorno: { status: 'Erro', codigo_erro: '8', erros: [{ erro: 'acesso bloqueado' }] } }.to_json)
    stub_request(:get, XML).with(query: hash_including({})).to_return(status: 200, body: "<retorno><xml_nfe>#{nfe}</xml_nfe></retorno>")
    stub_const(Finance::TinyNotesSync, :PAUSE, 0) { TinyNotesSyncJob.new.perform }
    assert_equal 'ok', TinyNote.find_by(tiny_id: 1).xml_state
    assert_match(/acesso bloqueado/, AiFix.where(subject: TinyNotesSyncJob::SUBJECT, status: 'falhou').last.reasoning)
  end

  test 'o lote de tudo sai com um ZIP por mes, pasta por empresa, planilha e o que faltou' do
    now = tiny_note
    old = tiny_note(2, issued_at: 2.months.ago)
    tiny_note(3, xml: nil)
    tiny_note(4, status: :cancelada).cancel_xml.attach(io: StringIO.new('<ev/>'), filename: 'c.xml', content_type: 'application/xml')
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

  test 'lote do mes e do filtro, um por vez, so para quem exporta e so os proprios' do
    tiny_note
    tiny_note(2, kind: 'devolucao')
    tiny_note(3, issued_at: 2.months.ago)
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
    get xml_wholesale_fiscal_note_path("t#{TinyNote.first.id}")
    assert_redirected_to root_path
  end
end
