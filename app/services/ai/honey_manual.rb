module Ai
  # O que o Agente Especialista sabe do Honey, lido do próprio sistema (muda junto com ele):
  #   - o mapa das telas: o menu (Navigation), com área, grupo, caminho e para que serve cada tela;
  #   - a ajuda de cada tela (config/honey/help.json: para que serve, quando usar, ações, situações, termos),
  #     o glossário e os fluxos do Correios;
  #   - as regras de negócio escritas para a IA (docs/ia/regras_de_negocio.md);
  #   - o comentário de cada modelo (o cabeçalho de app/models), que explica a tabela.
  module HoneyManual
    module_function

    RULES_DOC = Rails.root.join('docs/ia/regras_de_negocio.md')
    # Seções das regras que vão sempre no prompt (o resto se acha com a busca do manual).
    ALWAYS_SECTIONS = ['Empresa e operação', 'Fluxo B2C (Log03, pedidos do site)', 'Fluxo B2B no Honey (Log02, atacado, abastecimento e transferências)',
                       'Destinatários fixos de transferência'].freeze

    # Uma linha por tela: "Área › Grupo › Tela (/caminho) [id]: o que faz".
    def screens_index
      @screens_index ||= screens.map do |s|
        "- #{[s[:area], s[:group], s[:label]].compact.join(' › ')}#{" (#{s[:path]})" if s[:path]} [#{s[:id]}]: #{s[:desc]}"
      end.join("\n")
    end

    def screens
      @screens ||= begin
        view = PathView.new
        (Navigation.flatten(Navigation.menu) + Navigation.extras.map { |i| { item: i, area: nil, group: nil } }).filter_map do |entry|
          item = entry[:item]
          next if item[:hidden]

          path = begin
            item[:path]&.call(view)
          rescue StandardError
            nil
          end
          { id: item[:id], label: item[:label], desc: item[:desc], path:, area: entry[:area]&.dig(:title) || item[:section],
            group: entry[:group]&.dig(:label), perm: Array(item[:perm]).join(', ').presence, admin_only: item[:cond] == :admin }
        end
      end
    end

    def glossary = Array(Navigation.help['glossary']).map { |term, text| "- #{term}: #{text}" }.join("\n")

    def flows
      Navigation.help['flows'].to_h.map { |name, steps| "- #{name}: #{steps.map { |s| "#{s[0]} (#{s[1]})" }.join(' → ')}" }.join("\n")
    end

    def rules_sections
      @rules_sections ||= begin
        text = RULES_DOC.exist? ? RULES_DOC.read : ''
        text.split(/^## /).drop(1).to_h { |chunk| [chunk.lines.first.strip, chunk.lines.drop(1).join.strip] }
      end
    end

    def core_rules = ALWAYS_SECTIONS.filter_map { |t| (body = rules_sections[t]) && "### #{t}\n#{body}" }.join("\n\n")

    # Busca no manual: telas (menu + ajuda) e seções das regras que casam com os termos. Sem termos, a lista de telas.
    def search(text)
      terms = I18n.transliterate(text.to_s.downcase).split(/[^a-z0-9]+/).reject { |t| t.size < 3 }
      help = Navigation.help['screens'].to_h
      score = ->(blob) { terms.sum { |t| blob.scan(t).size } }
      hits = screens.filter_map do |s|
        detail = help[s[:id]] || {}
        blob = I18n.transliterate([s.values, detail.to_json].join(' ').downcase)
        points = terms.empty? ? 1 : score.call(blob)
        next if points.zero?

        [points, s.compact.merge(ajuda: detail.except('title').presence).compact]
      end
      rules = rules_sections.filter_map do |title, body|
        points = terms.empty? ? 0 : score.call(I18n.transliterate("#{title} #{body}".downcase))
        [points, { regra: title, texto: body.truncate(2_500) }] if points.positive?
      end
      { telas: hits.sort_by { |p, _| -p }.first(6).map(&:last), regras_de_negocio: rules.sort_by { |p, _| -p }.first(3).map(&:last) }
    end

    # Cabeçalho de comentário do modelo (explica a tabela) e a classe do modelo, se houver.
    def model_for(table)
      [table.classify, table.sub('_', '/').classify, table.classify.sub(/\A([A-Z][a-z]+)/) { "#{Regexp.last_match(1)}::" }].uniq.each do |name|
        model = name.safe_constantize
        return model if model.is_a?(Class) && model < ActiveRecord::Base && model.table_name == table
      end
      nil
    end

    def model_comment(model)
      file, = Object.const_source_location(model.name)
      return nil unless file && File.exist?(file)

      lines = File.readlines(file)
      start = lines.index { |l| l =~ /^\s*class\s+#{Regexp.escape(model.name.demodulize)}\b/ } || 0
      lines[0...start].reverse.take_while { |l| l.strip.start_with?('#') || l.strip.empty? || l =~ /^\s*module\s/ }
                      .reverse.grep(/^\s*#/).map { |l| l.strip.delete_prefix('#').strip }.reject { |l| l.start_with?('frozen_string_literal') }.join(' ').presence
    rescue StandardError
      nil
    end

    # Só para montar os caminhos do menu fora de uma tela (sem usuário nem parâmetros).
    class PathView
      include Rails.application.routes.url_helpers

      def params = ActionController::Parameters.new
      def current_user = User.new(id: 0)
      def controller_path = ''
      def action_name = ''
    end
  end
end
