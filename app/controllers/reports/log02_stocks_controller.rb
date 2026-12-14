require 'csv'

module Reports
  # Logística › Envios Log02 › Estoque Log02: o saldo de cada produto no armazém do atacado (conta 2 do
  # Correios), com busca, filtro "com saldo" e a planilha .csv. O Correios só responde um SKU por vez, então
  # o retrato vem da última atualização (Log02StockSnapshotJob); "Atualizar agora" roda uma nova.
  class Log02StocksController < ApplicationController
    guard_screen :dashboard_correios_b2b, actions: { refresh: :execute }

    def index
      @running = Log02StockRefresh.running
      @last = Log02StockRefresh.last_finished
      items = Log02StockItem.order(:sku).to_a
      names = Product.where(id: items.map(&:product_id).compact).pluck(:id, :shopify_product_name).to_h

      respond_to do |format|
        format.html { @rows = rows(items, names) }
        format.csv do
          send_data csv(items, names), filename: "estoque_log02_#{Time.current.strftime('%Y-%m-%d_%H%M')}.csv",
                                       type: 'text/csv; charset=utf-8', disposition: 'attachment'
        end
      end
    end

    def refresh
      if Log02StockRefresh.running
        redirect_to reports_log02_stocks_path, alert: 'Já tem uma atualização do estoque do Log02 em andamento.'
        return
      end

      refresh = Log02StockRefresh.create!(user: current_user, status: 'running', started_at: Time.current)
      Log02StockSnapshotJob.perform_later(refresh.id)
      redirect_to reports_log02_stocks_path, notice: 'Atualização iniciada: o Honey está consultando o saldo de cada produto no Correios (leva alguns minutos).'
    end

    private

    def rows(items, names)
      items.map do |item|
        state = if item.error.present? then 'erro'
                elsif item.total.to_i.positive? then 'com_saldo'
                else 'zerado'
                end
        { id: item.id, sku: item.sku, nome: names[item.product_id].presence || '—', total: item.total, reservado: item.reserved,
          disponivel: item.available, st: state, consulta: item.checked_at, erro: item.error }
      end
    end

    def csv(items, names)
      "﻿" + CSV.generate(col_sep: ';') do |out|
        out << ['SKU', 'Produto', 'Total no armazém', 'Reservado', 'Disponível', 'Consultado em', 'Erro']
        items.each do |item|
          out << [item.sku, names[item.product_id], item.total, item.reserved, item.available,
                  item.checked_at&.in_time_zone&.strftime('%d/%m/%Y %H:%M'), item.error]
        end
      end
    end
  end
end
