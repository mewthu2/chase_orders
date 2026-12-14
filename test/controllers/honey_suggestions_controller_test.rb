require 'test_helper'

class HoneySuggestionsControllerTest < ActionDispatch::IntegrationTest
  def setup
    @admin = User.create!(name: 'Admin Melhorias', email: 'admin_melhorias@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    @user = User.create!(name: 'Usuária Comum', email: 'usuaria_melhorias@example.com', password: 'password123')
    @other = User.create!(name: 'Outra Pessoa', email: 'outra_melhorias@example.com', password: 'password123')
  end

  def png
    Rack::Test::UploadedFile.new(StringIO.new("\x89PNG\r\n\x1a\n".b + ('0' * 20)), 'image/png', original_filename: 'print.png')
  end

  test 'any user sends a suggestion with link, notes and print' do
    sign_in @user
    get honey_suggestions_path(link: 'https://honey.test/pedidos')
    assert_response :success
    assert_select '#hsLink[value="https://honey.test/pedidos"]'

    assert_difference -> { HoneySuggestion.count } do
      post honey_suggestions_path, params: { honey_suggestion: { link: 'https://honey.test/pedidos', notes: 'Filtro por data', attachments: [png] } }
    end
    s = HoneySuggestion.last
    assert_equal @user, s.user
    assert_equal 'nova', s.status
    assert s.attachments.attached?
    assert_redirected_to honey_suggestions_path
  end

  test 'empty suggestion is rejected' do
    sign_in @user
    assert_no_difference -> { HoneySuggestion.count } do
      post honey_suggestions_path, params: { honey_suggestion: { link: '', notes: '' } }
    end
    assert_response :unprocessable_entity
  end

  test 'regular user sees only own suggestions and cannot respond' do
    mine = HoneySuggestion.create!(user: @user, notes: 'Minha ideia')
    theirs = HoneySuggestion.create!(user: @other, notes: 'Ideia da outra')
    sign_in @user

    get honey_suggestions_path
    assert_select '.hs-item', count: 1
    assert_match 'Minha ideia', response.body
    assert_no_match 'Ideia da outra', response.body

    get honey_suggestion_path(theirs)
    assert_redirected_to honey_suggestions_path
    get honey_suggestion_path(mine)
    assert_response :success
    assert_select '#hsResponse', count: 0

    patch honey_suggestion_path(mine), params: { honey_suggestion: { response: 'hack', status: 'feita' } }
    assert_nil mine.reload.response
    assert_equal 'nova', mine.status
  end

  test 'admin sees all, the header counts new ones, and responds' do
    HoneySuggestion.create!(user: @user, notes: 'Ideia 1')
    s = HoneySuggestion.create!(user: @other, notes: 'Ideia 2')
    sign_in @admin

    get honey_suggestions_path
    assert_select '.hs-item', count: 2
    assert_select '.hs-top-count', text: '2'

    patch honey_suggestion_path(s), params: { honey_suggestion: { response: 'Vamos fazer', status: 'em_analise' } }
    assert_redirected_to honey_suggestion_path(s)
    s.reload
    assert_equal 'Vamos fazer', s.response
    assert_equal 'em_analise', s.status
    assert_equal @admin, s.responded_by

    sign_in @other
    get honey_suggestion_path(s)
    assert_select '.hs-answer', text: /Vamos fazer/
  end

  test 'the admin answer can carry prints, shown to whoever suggested' do
    s = HoneySuggestion.create!(user: @user, notes: 'Aumentar o chat')
    sign_in @admin

    patch honey_suggestion_path(s), params: { honey_suggestion: { status: 'feita', response: 'Feito! Veja o print.', response_attachments: [png] } }

    s.reload
    assert_equal 'feita', s.status
    assert s.response_attachments.attached?
    assert_not s.attachments.attached?, 'o print da resposta não se mistura com os da sugestão'

    sign_in @user
    get honey_suggestion_path(s)
    assert_select '.hs-answer .ticket-attachments img', 1
  end
end
