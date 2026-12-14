# Consulta no Correios (conta do atacado, Log02) o saldo de todos os SKUs cadastrados e grava em
# Log02StockItem, para o relatório Estoque Log02 e a planilha. O Correios só responde um SKU por vez:
# vai em paralelo, MAX_THREADS consultas por vez (as threads só fazem HTTP, o banco fica na thread do job).
class Log02StockSnapshotJob < ActiveJob::Base
  queue_as :stock_sync

  MAX_THREADS = 8
  TIMEOUT = 15

  def perform(refresh_id)
    refresh = Log02StockRefresh.find(refresh_id)
    products = Product.where.not(sku: [nil, '']).order(:id).pluck(:sku, :id)
                      .uniq { |sku, _| sku.strip.upcase }
    refresh.update!(status: 'running', total: products.size, started_at: Time.current)

    products.each_slice(MAX_THREADS * 10) do |slice|
      results = slice.each_slice(MAX_THREADS).flat_map do |group|
        group.map { |sku, id| [sku.strip, id, Thread.new { fetch(sku.strip) }] }.map { |sku, id, thread| [sku, id, thread.value] }
      end
      save(results)
      refresh.update!(done: refresh.done + results.size, failed: refresh.failed + results.count { |_, _, r| r[:error] })
    end

    refresh.update!(status: 'done', finished_at: Time.current)
  rescue StandardError => e
    refresh&.update(status: 'error', finished_at: Time.current, error: "#{e.class}: #{e.message}".truncate(500))
    # Aviso no sino para a equipe (falha de rotina não fica só no log).
    AiFix.log!(kind: 'fila', status: 'falhou', subject: 'Estoque Log02 (relatório)',
               summary: 'A atualização do estoque do Log02 parou no meio; o relatório mostra o retrato anterior.',
               reasoning: "#{e.class}: #{e.message}")
    raise
  end

  private

  def fetch(sku)
    response = Correios::Orders.get_stock(ERB::Util.url_encode(sku), from_tiny2: true, timeout: TIMEOUT)
    return { error: "Correios respondeu #{response.code}" } unless response.success?

    data = JSON.parse(response.body)
    { total: data['total'].to_i, reserved: data['reservado'].to_i, available: data['disponivel'].to_i }
  rescue StandardError, Timeout::Error => e
    { error: "#{e.class}: #{e.message}".truncate(250) }
  end

  # MySQL: o ON DUPLICATE KEY usa o índice único de sku.
  def save(results)
    now = Time.current
    rows = results.map do |sku, product_id, r|
      { sku: sku, product_id: product_id, total: r[:total], reserved: r[:reserved], available: r[:available],
        error: r[:error], checked_at: now, created_at: now, updated_at: now }
    end
    Log02StockItem.upsert_all(rows, update_only: %i[product_id total reserved available error checked_at])
  end
end
