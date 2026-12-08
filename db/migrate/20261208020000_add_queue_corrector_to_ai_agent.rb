# Corretor de filas do Agente de Completude de Pedidos (criação no Correios, emissão da nota e envio do XML,
# site e B2B): liga/desliga e as regras iniciais da área "fila" (docs/ia/regras_de_negocio.md).
# Segura para rodar a qualquer momento.
class AddQueueCorrectorToAiAgent < ActiveRecord::Migration[8.1]
  class Rule < ActiveRecord::Base
    self.table_name = 'ai_rules'
  end

  def up
    add_column :ai_agent_settings, :queue_enabled, :boolean, default: true, null: false unless column_exists?(:ai_agent_settings, :queue_enabled)

    path = Rails.root.join('docs/ia/regras_de_negocio.md')
    return unless table_exists?(:ai_rules) && File.exist?(path)

    File.read(path).split(/^## /).drop(1).each_with_index do |chunk, index|
      title, *lines = chunk.lines
      tags_line = lines.find { |l| l.start_with?('Tags:') }.to_s
      tags = tags_line.delete_prefix('Tags:').split(',').map(&:strip)
      next unless tags.include?('fila') && !Rule.exists?(title: title.strip, source: 'sistema')

      Rule.create!(title: title.strip, body: (lines - [tags_line]).join.strip, source: 'sistema', position: (index + 1) * 10,
                   areas: tags.join(','), active: true)
    end
  end

  def down; end
end
