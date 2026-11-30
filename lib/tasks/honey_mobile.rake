# Gera app/assets/stylesheets/honey_mobile_fonts.css: as letras maiores no celular.
#
# As folhas do painel (admin.scss, honey.css, whatsapp_support.css) fixam quase todos os
# tamanhos em px pensando no computador (13px de base, 11–12px em legendas). Esta tarefa lê
# as folhas compiladas e repete cada declaração de fonte, na mesma ordem e com o mesmo
# seletor, dentro de @media (max-width: 720px), com o tamanho aumentado. Como a ordem e a
# especificidade são as mesmas, a cascata continua igual à do computador — só maior.
# Estilos inline das telas (style="font-size: 12px") também ganham uma regra própria.
#
# Rodar de novo depois de mexer em tamanhos de fonte nas folhas:
#   bin/rails honey:mobile_fonts
namespace :honey do
  desc 'Gera a folha de fontes maiores para o celular (honey_mobile_fonts.css)'
  task mobile_fonts: :environment do
    require 'crass'

    sheets = %w[admin honey whatsapp_support]
    breakpoint = 720

    bump = lambda do |px|
      if px <= 14 then px + 2
      elsif px < 16 then 16 + (px - 14) / 2.0
      else px
      end
    end
    fmt = ->(n) { n.to_f == n.to_i ? n.to_i.to_s : n.round(2).to_s }

    scale_value = lambda do |prop|
      prop[:children].map do |tok|
        if tok[:node] == :dimension && tok[:unit] == 'px'
          "#{fmt.(bump.(tok[:value]))}px"
        else
          tok[:raw] || Crass::Parser.stringify([tok])
        end
      end.join.strip
    end

    walk = nil
    walk = lambda do |nodes, out, depth|
      nodes.each do |node|
        case node[:node]
        when :style_rule
          decls = node[:children].select { |c| c[:node] == :property && %w[font-size font].include?(c[:name]) }
          next if decls.empty?

          body = decls.map { |d| "#{d[:name]}: #{scale_value.(d)}#{' !important' if d[:important]}" }.join('; ')
          out << "#{'  ' * depth}#{node[:selector][:value].strip} { #{body}; }"
        when :at_rule
          next unless %w[media supports].include?(node[:name])

          prelude = Crass::Parser.stringify(node[:prelude]).strip
          # Regras só de impressão ou de telas largas não chegam ao celular.
          next if node[:name] == 'media' && prelude =~ /\bprint\b/ && prelude !~ /screen/
          next if node[:name] == 'media' && prelude !~ /,/ &&
                  (m = prelude.match(/min-width:\s*([\d.]+)px/)) && m[1].to_f > breakpoint

          inner = []
          walk.(Crass::Parser.parse_rules(node[:block], preserve_comments: false), inner, depth + 1)
          next if inner.empty?

          out << "#{'  ' * depth}@#{node[:name]} #{prelude} {"
          out.concat(inner)
          out << "#{'  ' * depth}}"
        end
      end
    end

    rules = []
    sheets.each do |name|
      css = Rails.application.assets["#{name}.css"].to_s.delete_prefix("﻿")
      rules << "  /* #{name} */"
      walk.(Crass.parse(css, preserve_comments: false), rules, 1)
    end

    # Estilos inline nas telas (style="font-size: 12px").
    inline = Dir[Rails.root.join('app/views/**/*.erb')].flat_map do |f|
      File.read(f).scan(/style="[^"]*?font-size:\s*([\d.]+)px/).flatten
    end.map(&:to_f).uniq.sort.select { |px| bump.(px) != px }
    unless inline.empty?
      rules << '  /* estilos inline das telas */'
      inline.each do |px|
        v = fmt.(px)
        rules << %(  body.honey [style*="font-size:#{v}px"], body.honey [style*="font-size: #{v}px"] { font-size: #{fmt.(bump.(px))}px !important; })
      end
    end

    header = <<~CSS
      /* ARQUIVO GERADO por `bin/rails honey:mobile_fonts` (lib/tasks/honey_mobile.rake). Não editar à mão.
         Repete as declarações de fonte de #{sheets.join(', ')} com tamanhos maiores no celular
         (até #{breakpoint}px): 13px vira 15px, 12px vira 14px, 11px vira 13px; de 16px para cima não muda. */
    CSS
    path = Rails.root.join('app/assets/stylesheets/honey_mobile_fonts.css')
    File.write(path, "#{header}@media (max-width: #{breakpoint}px) {\n#{rules.join("\n")}\n}\n")
    puts "#{path.relative_path_from(Rails.root)}: #{rules.size} linhas"
  end
end
