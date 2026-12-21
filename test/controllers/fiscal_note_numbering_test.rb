require 'test_helper'
require 'webmock/minitest'
require 'minitest/mock'
require_relative '../support/nfe_company_factory'

class FiscalNoteNumberingTest < ActionDispatch::IntegrationTest
  include NfeCompanyFactory
  self.fixture_table_names = []

  def setup
    Profile.find_or_create_by!(id: Profile::USER) { |profile| profile.name = 'Usuário' }
    Profile.find_or_create_by!(id: Profile::ADMIN) { |profile| profile.name = 'Administrador' }
    @admin = User.create!(name: 'Admin', email: 'admin_number@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    @company = create_nfe_company(environment: :producao, nfe_series: 3, next_nfe_number: 41, next_nfe_number_homologation: 8)
    @rejected = @company.fiscal_notes.create!(environment: :producao, series: 3, number: 40, status: :rejeitada, sefaz_status_code: '539')
    sign_in @admin
  end

  def adjust(number, **overrides)
    patch update_next_number_fiscal_notes_path(company_id: @company.id),
          params: { environment: 'producao', series: 3, current_number: 41, next_number: number }.merge(overrides)
  end

  test 'an ordinary administrator can open the adjustment from a 539 rejection and change only the next number' do
    refute @admin.super_admin?
    authorized = @company.fiscal_notes.create!(environment: :producao, series: 3, number: 39, status: :autorizada,
                                              protocol: '131000000000001', authorized_at: Time.current, access_key: '1' * 44)
    authorized.xml.attach(FiscalNote.uploaded_xml('<nfeProc/>', 'authorized.xml'))
    before = [authorized.reload.attributes, @rejected.reload.attributes, authorized.xml.blob_id]
    path = fiscal_notes_path(ajustar: @company.id, anchor: "empresa-#{@company.id}")
    get fiscal_note_path(authorized)
    assert_select "a[href='#{path}']", count: 0
    get fiscal_note_path(@rejected)
    assert_select "a[href='#{path}']", text: 'Ajustar próximo número'
    get path
    assert_select "#empresa-#{@company.id} details[open] form[action='#{update_next_number_fiscal_notes_path(company_id: @company.id)}']" do
      assert_select 'input[name=next_number][min="1"][max="999999999"]'
      assert_select 'input[name=current_number][value="41"]'
    end

    Nfe::Transmitter.stub(:call, ->(*, **) { flunk 'ajustar não deve transmitir' }) do
      assert_no_difference 'FiscalNote.count' do
        adjust 70, status: 'assinada', number: 99, next_nfe_number_homologation: 999
      end
    end
    assert_redirected_to fiscal_notes_path(anchor: "empresa-#{@company.id}")
    assert_equal [70, 8], @company.reload.values_at(:next_nfe_number, :next_nfe_number_homologation)
    assert_equal before, [authorized.reload.attributes, @rejected.reload.attributes, authorized.xml.blob_id]
    log = Log.find_by!(action_type: 'update_next_nfe_number', resource_id: @company.id, user: @admin)
    assert_equal [41, 70], [log.old_values_parsed['number'], log.new_values_parsed['number']]
    assert_equal({ 'series' => 3, 'environment' => 'producao' }, log.details_parsed)
  end

  test 'screen permissions alone cannot change either counter, including through the company form' do
    editor = User.create!(name: 'Editor', email: 'editor_number@example.com', password: 'password123')
    profile = Profile.create!(name: 'Editor fiscal')
    profile.screen_actions = { fiscal_notes: 'VCEPX', companies: 'VCE' }
    profile.save!
    editor.profiles << profile
    sign_in editor
    assert editor.can?(:fiscal_notes, 'E')
    get fiscal_notes_path
    assert_response :success
    assert_select 'input[name=next_number]', count: 0
    get fiscal_note_path(@rejected)
    assert_select 'a', text: 'Ajustar próximo número', count: 0
    adjust 70
    assert_redirected_to root_path
    get edit_company_path(@company)
    assert_select 'input[name="company[next_nfe_number]"][disabled]'
    assert_select 'input[name="company[next_nfe_number_homologation]"][disabled]'
    %i[next_nfe_number next_nfe_number_homologation].each do |field|
      patch company_path(@company), params: { company: { field => 70 } }
      assert_redirected_to root_path
    end
    patch company_path(@company), params: { company: { trade_name: 'Novo nome' } }
    assert_redirected_to companies_path
    assert_equal ['Novo nome', 41, 8], @company.reload.values_at(:trade_name, :next_nfe_number, :next_nfe_number_homologation)
  end

  test 'malformed, unchanged, taken and lower numbers cannot move the sequence into recorded notes' do
    @company.fiscal_notes.create!(number: 50, series: 3, environment: :producao, status: :autorizada)
    assert_no_difference "Log.where(action_type: 'update_next_nfe_number').count" do
      [nil, '', '0', '-2', '51.1', '051', '51abc', '5e3', '1000000000', '41', '40', '49', '50'].each do |value|
        adjust value
        assert flash[:alert].present?, value.inspect
        assert_equal 41, @company.reload.next_nfe_number
      end
    end
    patch company_path(@company), params: { company: { next_nfe_number: 50 } }
    assert_response :unprocessable_entity
    assert_equal 41, @company.reload.next_nfe_number
  end

  test 'a stale form cannot overwrite a concurrent reservation, a series switch or an environment switch' do
    @company.advance_nfe_number!(41)
    adjust 70
    assert_equal 42, @company.reload.next_nfe_number
    adjust 70, current_number: 42, series: 2
    assert_equal 42, @company.reload.next_nfe_number
    @company.update!(environment: :homologacao)
    adjust 70, current_number: 8
    assert_equal [42, 8], @company.reload.values_at(:next_nfe_number, :next_nfe_number_homologation)
    @company.update!(active: false)
    adjust 70, current_number: 8, environment: 'homologacao'
    assert_equal 8, @company.reload.next_nfe_number_homologation
  end

  test 'another company, series or environment does not block homologation' do
    other = create_nfe_company(cnpj: '45723174000110')
    other.fiscal_notes.create!(series: 3, number: 30, environment: :homologacao, status: :autorizada)
    @company.fiscal_notes.create!(series: 2, number: 30, environment: :homologacao, status: :autorizada)
    @company.update!(environment: :homologacao)
    adjust 30, current_number: 8, environment: 'homologacao'
    assert_equal [41, 30], @company.reload.values_at(:next_nfe_number, :next_nfe_number_homologation)
    assert_equal 1, other.reload.next_nfe_number_homologation
  end

  test 'an old company form cannot silently undo a manual adjustment' do
    get edit_company_path(@company)
    assert_select 'input[name="original_numbers[next_nfe_number]"][value="41"]'
    adjust 70
    original = { next_nfe_number: 41 }
    patch company_path(@company), params: { original_numbers: original, company: { next_nfe_number: 41, trade_name: 'Loja' } }
    assert_redirected_to companies_path
    assert_equal ['Loja', 70], @company.reload.values_at(:trade_name, :next_nfe_number)

    patch company_path(@company), params: { original_numbers: original, company: { next_nfe_number: 80 } }
    assert_response :unprocessable_entity
    assert_equal 70, @company.reload.next_nfe_number
  end
end
