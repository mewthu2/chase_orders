require 'test_helper'
require 'webmock/minitest'

# Melhoria #5: estoque do Log02 (conta 2 do Correios) em relatório, com .csv.
class Reports::Log02StocksControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  STOCK_URL = 'https://correios.example.com/itens/'.freeze

  def setup
    ENV['CORREIOS_ESTOQUE'] = STOCK_URL
    @admin = User.create!(name: 'Admin Log02', email: 'admin_log02_rep@example.com', password: 'password123')
    @admin.profiles << Profile.find(Profile::ADMIN)
    @top = Product.create!(sku: 'TOP-1656-P', shopify_product_name: 'Top Pure Seamless Tibetan Red')
    @leg = Product.create!(sku: 'LEG-1629-P', shopify_product_name: 'Legging Pure Seamless Magnet')
    sign_in @admin
  end

  test 'the job reads every SKU from the Log02 account and the report and the csv show it' do
    stub_request(:get, "#{STOCK_URL}TOP-1656-P/estoque").to_return(status: 200, body: { total: 210, reservado: 10, disponivel: 200 }.to_json)
    stub_request(:get, "#{STOCK_URL}LEG-1629-P/estoque").to_return(status: 500, body: 'erro')

    assert_enqueued_with(job: Log02StockSnapshotJob) { post reports_refresh_log02_stocks_path }
    assert_redirected_to reports_log02_stocks_path
    perform_enqueued_jobs

    refresh = Log02StockRefresh.last
    assert_equal ['done', 2, 2, 1], [refresh.status, refresh.total, refresh.done, refresh.failed]
    top = Log02StockItem.find_by!(sku: 'TOP-1656-P')
    assert_equal [210, 10, 200], [top.total, top.reserved, top.available]
    assert_match(/500/, Log02StockItem.find_by!(sku: 'LEG-1629-P').error)

    get reports_log02_stocks_path
    assert_response :success
    assert_includes response.body, 'TOP-1656-P'
    assert_includes response.body, 'Tibetan Red'

    get reports_log02_stocks_path(format: :csv)
    assert_response :success
    assert_match(/attachment; filename="estoque_log02_/, response.headers['Content-Disposition'])
    assert_includes response.body, 'TOP-1656-P;Top Pure Seamless Tibetan Red;210;10;200'
  end

  test 'a second refresh is not started while one is running' do
    Log02StockRefresh.create!(status: 'running', started_at: Time.current)

    assert_no_enqueued_jobs { post reports_refresh_log02_stocks_path }
    assert_match(/em andamento/, flash[:alert])
  end

  test 'a user without the Log02 screen is kept out' do
    user = User.create!(name: 'Sem Log02', email: 'sem_log02_rep@example.com', password: 'password123')
    user.profiles << Profile.create!(name: 'Sem Log02 Perfil')
    sign_in user

    get reports_log02_stocks_path
    assert_redirected_to root_path
  end
end
