require 'csv'
require 'rubyXL'
require 'rubyXL/convenience_methods'
require 'prawn'
require 'prawn/table'

Prawn::Fonts::AFM.hide_m17n_warning = true

module Ai
  # Arquivo que o Agente de Estoque monta a pedido (Ai::StockTools#make_file): planilha Excel, CSV (separado por ";",
  # abre direto no Excel em português) ou PDF em tabela, com título, quem pediu e quando.
  class StockFile
    TYPES = {
      'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      'csv' => 'text/csv',
      'pdf' => 'application/pdf'
    }.freeze
    NAVY = '0D1B2A'.freeze
    BLUE = '1F6FEB'.freeze
    MUTED = '6E7781'.freeze
    ZEBRA = 'F3F7FD'.freeze
    LINE = 'D8DEE4'.freeze
    MAX_PDF_ROWS = 5_000

    def initialize(title:, columns:, rows:, note: nil, author: nil)
      @title = title.to_s.strip.first(120)
      @columns = columns.map(&:to_s)
      @rows = rows.map { |r| Array(r).first(@columns.size) + Array.new([@columns.size - Array(r).size, 0].max) }
      @note = note
      @author = author
      @at = Time.current
    end

    def filename(format) = "#{I18n.transliterate(@title).parameterize.presence || 'estoque'}-#{@at.strftime('%Y%m%d-%H%M')}.#{format}"

    def render(format)
      case format.to_s
      when 'csv' then csv
      when 'pdf' then pdf
      else xlsx
      end
    end

    private

    def csv
      "﻿" + CSV.generate(col_sep: ';') do |out|
        out << @columns
        @rows.each { |r| out << r.map { |v| v.is_a?(Float) ? v.to_s.tr('.', ',') : v } }
      end
    end

    def xlsx
      book = RubyXL::Workbook.new
      sheet = book[0]
      sheet.sheet_name = I18n.transliterate(@title).gsub(%r{[\[\]*/\\?:]}, ' ').first(31).presence || 'Estoque'
      @columns.each_with_index { |c, i| sheet.add_cell(0, i, c).change_font_bold(true) }
      @rows.each_with_index do |row, r|
        row.each_with_index do |value, i|
          next if value.nil?

          sheet.add_cell(r + 1, i, value.is_a?(Numeric) ? value : value.to_s)
        end
      end
      @columns.each_with_index do |c, i|
        longest = ([c.to_s.size] + @rows.first(500).map { |r| r[i].to_s.size }).max
        sheet.change_column_width(i, longest.clamp(8, 50) + 2)
      end
      sheet.change_row_fill(0, 'DDE8F7')
      book.stream.string
    end

    def pdf
      wide = @columns.size > 5
      doc = Prawn::Document.new(page_size: 'A4', page_layout: wide ? :landscape : :portrait, margin: [32, 28, 40, 28],
                                info: { Title: @title, Creator: 'Honey Chase · Agente de Estoque' })
      doc.font 'Helvetica'
      doc.fill_color NAVY
      doc.text safe(@title), size: 16, style: :bold
      doc.fill_color MUTED
      doc.text safe("Gerado pelo Agente de Estoque em #{I18n.l(@at, format: '%d/%m/%Y %H:%M')}#{" a pedido de #{@author}" if @author}"), size: 8.5
      doc.text safe(@note), size: 9, color: '1F2328' if @note
      doc.move_down 10
      doc.fill_color '1F2328'

      rows = @rows.first(MAX_PDF_ROWS)
      data = [@columns.map { |c| safe(c) }] + rows.map { |r| r.map { |v| safe(cell(v)) } }
      size = @columns.size > 9 ? 6.5 : (@columns.size > 6 ? 7.5 : 8.5)
      numeric = @columns.each_index.select { |i| rows.first(200).map { |r| r[i] }.compact.all?(Numeric) && rows.any? { |r| !r[i].nil? } }
      doc.table(data, header: true, width: doc.bounds.width, column_widths: widths(rows, doc.bounds.width, size), cell_style: { size:, padding: [3, 4], border_color: LINE, border_width: 0.5 }) do |t|
        t.row(0).font_style = :bold
        t.row(0).background_color = BLUE
        t.row(0).text_color = 'FFFFFF'
        (1...data.size).each { |i| t.row(i).background_color = ZEBRA if i.even? }
        numeric.each { |i| t.column(i).style(align: :right) }
      end
      if @rows.size > MAX_PDF_ROWS
        doc.move_down 6
        doc.text safe("Mostrando #{MAX_PDF_ROWS} de #{@rows.size} linhas. Peça a planilha para ver todas."), size: 8, color: MUTED
      end
      totals = numeric.map { |i| [@columns[i], rows.sum { |r| r[i].to_f }] }
      if totals.any? && rows.size > 1
        doc.move_down 6
        doc.text safe("Totais: #{totals.map { |c, v| "#{c}: #{number(v)}" }.join(' · ')}"), size: 8.5, style: :bold
      end
      doc.number_pages '<page>/<total>', at: [doc.bounds.right - 60, -12], width: 60, align: :right, size: 8
      doc.render
    end

    # Largura de cada coluna pelo conteúdo (a palavra mais longa do cabeçalho e o texto típico das linhas), para o SKU
    # e os números não quebrarem e o nome do produto ficar com o resto.
    def widths(rows, total, size)
      sample = rows.first(300)
      weights = @columns.each_with_index.map do |c, i|
        texts = sample.map { |r| cell(r[i]) }.sort_by(&:size)
        typical = texts[(texts.size * 0.9).floor - 1].to_s.size if texts.any?
        [c.split.map(&:size).max.to_i, typical.to_i, 3].max.clamp(3, 45)
      end
      scale = total / weights.sum
      weights.map { |w| w * scale }
    end

    def cell(value)
      value.is_a?(Numeric) ? number(value) : value.to_s
    end

    def number(value)
      value = value.to_f
      ActiveSupport::NumberHelper.number_to_delimited(value % 1 == 0 ? value.to_i : value.round(2), delimiter: '.', separator: ',')
    end

    # As fontes do PDF (Windows-1252) não têm emoji e alguns símbolos: troca o que não cabe.
    def safe(text) = text.to_s.tr('−', '-').encode('Windows-1252', invalid: :replace, undef: :replace, replace: '').encode('UTF-8')
  end
end
