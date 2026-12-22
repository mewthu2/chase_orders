require 'test_helper'
require 'webmock/minitest'
require_relative '../support/nfe_company_factory'

class StandaloneNotesControllerTest < ActionDispatch::IntegrationTest
  include NfeCompanyFactory
  self.fixture_table_names = []

  def setup
    Profile.find_or_create_by!(id: Profile::ADMIN) { |profile| profile.name = 'Administrador' }
    @admin = User.create!(name: 'Admin Avulsas', email: 'admin_avulsas@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    @company = create_nfe_company
    @branch = create_nfe_company(cnpj: '11.222.333/0002-62', legal_name: 'Filial')
    @nature = create_sale_nature(@company, description: 'Transferência', kind: :transfer, default_for_kind: false, cfop: '?152', final_consumer: false)
    Product.create!(sku: 'SKU-1', ncm: '61091000', shopify_product_name: 'Camiseta', price: '100')
    sign_in @admin
  end

  def form(overrides = {})
    { company_id: @company.id, operation_nature_id: @nature.id, recipient_mode: 'empresa', recipient_company_id: @branch.id, freight_mode: '9',
      items: { '0' => { sku: 'SKU-1', quantity: '2', unit_price: '10' } } }.merge(overrides)
  end

  test 'gera o rascunho, lista, corrige e exclui devolvendo o numero' do
    get new_standalone_note_path
    assert_response :success
    assert_select 'select[name=company_id] option', text: /Belo Horizonte/

    number = @company.current_nfe_number
    post standalone_notes_path, params: form
    note = FiscalNote.last
    assert_redirected_to fiscal_note_path(note)
    assert note.rascunho? && note.standalone?

    get fiscal_note_path(note)
    assert_select 'a[href=?]', new_standalone_note_path(de: note.id), text: /Corrigir/
    get standalone_notes_path
    assert_response :success
    assert_select 'td', text: /Filial/
    get wholesale_fiscal_notes_path(mes: 'todos', amb: 'todos')
    assert_response :success
    assert_match 'Filial', response.body

    get new_standalone_note_path(de: note.id)
    assert_select "input[name=replaces_id][value='#{note.id}']"
    assert_no_difference('FiscalNote.count') { post standalone_notes_path, params: form(replaces_id: note.id) }

    assert_difference('FiscalNote.count', -1) { delete standalone_note_path(note) }
    assert_equal number, @company.reload.current_nfe_number
  end

  test 'erro volta para a tela com o que foi digitado' do
    post standalone_notes_path, params: form(items: { '0' => { sku: 'SKU-1', quantity: '', unit_price: '10' } })
    assert_response :unprocessable_entity
    assert_match 'quantidade de SKU-1', response.body
    assert_select 'form[data-standalone-note-items-value*="SKU-1"]'
    assert_equal 0, FiscalNote.count
  end

  test 'natureza de outra empresa e recusada' do
    foreign = create_sale_nature(@branch)
    post standalone_notes_path, params: form(operation_nature_id: foreign.id)
    assert_response :unprocessable_entity
    assert_match 'Escolha a natureza', response.body
  end

  test 'buscas da tela' do
    get products_standalone_notes_path(query: 'camis')
    assert_equal 'SKU-1', response.parsed_body['products'][0]['sku']
    get products_standalone_notes_path(skus: "SKU-1\nNADA")
    assert_equal 1, response.parsed_body['products'].size
    get entry_standalone_notes_path(chave: '123', empresa: @company.id)
    assert_equal 'invalid', response.parsed_body['status']
    Client.create!(responsible_name: 'Lojista Um', registration: '08.980.135/0001-72')
    get recipients_standalone_notes_path(query: 'lojista')
    assert_equal 'Lojista Um', response.parsed_body['recipients'][0]['name']
    get new_operation_nature_path(modelo: 'devolucao', empresa: @company.id)
    assert_select 'input[name="operation_nature[cfop]"][value="?202"]'
  end

  test 'sem permissao nao entra' do
    Profile.find_or_create_by!(id: Profile::USER) { |profile| profile.name = 'Usuário' }
    user = User.create!(name: 'Sem Acesso', email: 'sem_avulsa@example.com', password: 'password123')
    sign_in user
    post standalone_notes_path, params: form
    assert_equal 0, FiscalNote.count
    assert_response :redirect
  end
end
