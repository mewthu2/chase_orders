# Regra que o Agente de Completude de Pedidos segue (a base de conhecimento dele). A equipe edita na tela do
# agente; as "aprendidas" nascem quando alguém marca uma correção da IA como errada e explica o certo.
class AiRule < ApplicationRecord
  AREAS = {
    'geral' => 'Geral', 'ncm' => 'NCM do produto', 'endereco' => 'Endereço / CEP', 'nota_fiscal' => 'Nota fiscal',
    'fila' => 'Filas (Correios, nota e XML)'
  }.freeze
  SOURCES = {
    'sistema' => ['Regra inicial', 'gray'], 'equipe' => ['Escrita pela equipe', 'blue'], 'aprendido' => ['Aprendida', 'purple']
  }.freeze
  # Regras aprendidas que entram no prompt por área (as mais recentes), para ele não crescer sem fim.
  LEARNED_LIMIT = 40

  belongs_to :ai_fix, optional: true
  belongs_to :user, optional: true

  validates :title, :body, presence: true
  validates :source, inclusion: { in: SOURCES.keys }
  validate :known_areas

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:position, :id) }

  def area_list = areas.to_s.split(',').map(&:strip).compact_blank
  def area_list=(list)
    self.areas = Array(list).map(&:to_s).compact_blank.uniq.join(',').presence || 'geral'
  end

  def learned? = source == 'aprendido'

  # Regras ativas das áreas pedidas (as gerais sempre entram).
  def self.for_areas(*areas)
    wanted = areas.map(&:to_s) | ['geral']
    rules = active.ordered.to_a.select { |r| (r.area_list & wanted).any? }
    learned, fixed = rules.partition(&:learned?)
    fixed + learned.sort_by(&:id).last(LEARNED_LIMIT)
  end

  # Regras iniciais a partir de docs/ia/regras_de_negocio.md (cada "## Título" com a linha "Tags:").
  # A migração faz o mesmo em produção; aqui serve para os testes e para restaurar as regras do sistema.
  def self.import_docs!(path = Rails.root.join('docs/ia/regras_de_negocio.md'))
    File.read(path).split(/^## /).drop(1).each_with_index.map do |chunk, index|
      title, *lines = chunk.lines
      tags_line = lines.find { |l| l.start_with?('Tags:') }.to_s
      rule = find_or_initialize_by(title: title.strip, source: 'sistema')
      rule.body = (lines - [tags_line]).join.strip
      rule.area_list = tags_line.delete_prefix('Tags:').split(',').map(&:strip)
      rule.position = (index + 1) * 10 if rule.new_record?
      rule.save!
      rule
    end
  end

  private

  def known_areas
    errors.add(:areas, 'inválida') if area_list.empty? || (area_list - AREAS.keys).any?
  end
end
