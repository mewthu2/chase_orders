# Agente de pedidos e logística (IA que destrava pedidos parados):
#   ai_fixes           o que a IA fez (ou decidiu não fazer), com antes/depois, motivo e a avaliação da equipe
#   ai_rules           as regras que a IA segue (base de conhecimento), editáveis na tela; as "aprendidas"
#                      nascem das avaliações "Errado" da equipe
#   ai_agent_settings  liga/desliga de cada corretor, confiança mínima, modelo e instruções gerais (uma linha)
# As regras iniciais vêm de docs/ia/regras_de_negocio.md. Segura para rodar a qualquer momento.
class CreateAiFixes < ActiveRecord::Migration[8.1]
  class SeedRule < ActiveRecord::Base
    self.table_name = 'ai_rules'
  end

  def up
    create_table :ai_fixes, if_not_exists: true do |t|
      t.string :kind, null: false           # ncm, endereco, nota_fiscal
      t.string :status, null: false         # aplicada, sem_alteracao, falhou
      t.string :subject, null: false        # o que foi tratado: modelo do SKU, pedido, nota
      t.string :record_type
      t.bigint :record_id
      t.string :source                      # modelo_irmao, ia
      t.text :summary
      t.text :reasoning
      t.decimal :confidence, precision: 4, scale: 3
      t.json :field_changes
      t.json :payload
      t.string :model
      t.string :feedback                    # certo, errado
      t.text :feedback_note
      t.bigint :feedback_user_id
      t.datetime :feedback_at
      t.timestamps
    end
    add_index :ai_fixes, [:kind, :created_at], if_not_exists: true
    add_index :ai_fixes, [:record_type, :record_id], if_not_exists: true
    add_index :ai_fixes, :created_at, if_not_exists: true

    create_table :ai_rules, if_not_exists: true do |t|
      t.string :title, null: false
      t.text :body, null: false
      t.string :areas, null: false, default: 'geral' # geral, ncm, endereco, nota_fiscal (separadas por vírgula)
      t.string :source, null: false, default: 'equipe' # sistema, equipe, aprendido
      t.boolean :active, null: false, default: true
      t.integer :position, null: false, default: 0
      t.bigint :ai_fix_id
      t.bigint :user_id
      t.timestamps
    end
    add_index :ai_rules, [:active, :position], if_not_exists: true

    create_table :ai_agent_settings, if_not_exists: true do |t|
      t.boolean :enabled, null: false, default: true
      t.boolean :ncm_enabled, null: false, default: true
      t.boolean :address_enabled, null: false, default: true
      t.boolean :note_enabled, null: false, default: true
      t.decimal :min_confidence, precision: 4, scale: 3, null: false, default: 0
      t.string :model
      t.text :instructions
      t.timestamps
    end

    seed_rules
  end

  def down
    drop_table :ai_agent_settings, if_exists: true
    drop_table :ai_rules, if_exists: true
    drop_table :ai_fixes, if_exists: true
  end

  private

  def seed_rules
    return if SeedRule.exists?

    path = Rails.root.join('docs/ia/regras_de_negocio.md')
    return unless File.exist?(path)

    File.read(path).split(/^## /).drop(1).each_with_index do |chunk, index|
      title, *lines = chunk.lines
      tags_line = lines.find { |l| l.start_with?('Tags:') }.to_s
      SeedRule.create!(title: title.strip, body: (lines - [tags_line]).join.strip, source: 'sistema', position: (index + 1) * 10,
                       areas: tags_line.delete_prefix('Tags:').split(',').map(&:strip).join(',').presence || 'geral')
    end
  end
end
