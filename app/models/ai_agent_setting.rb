# Configuração do Agente de Completude de Pedidos (uma linha só). AI_DOCTOR=off no servidor desliga tudo.
class AiAgentSetting < ApplicationRecord
  CORRECTORS = { ncm: :ncm_enabled, endereco: :address_enabled, nota_fiscal: :note_enabled, fila: :queue_enabled }.freeze

  validates :min_confidence, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 }

  def self.current
    first || create!
  rescue ActiveRecord::StatementInvalid
    new # tabela ainda não criada (migração pendente): valores padrão
  end

  # Corretor ligado? (:ncm, :endereco, :nota_fiscal, :fila)
  def self.on?(corrector)
    return false if ENV['AI_DOCTOR'] == 'off'

    setting = current
    setting.enabled && setting[CORRECTORS.fetch(corrector.to_sym)]
  end

  # Confiança da IA abaixo do mínimo configurado: não aplica.
  def self.below_minimum?(confidence)
    min = current.min_confidence.to_f
    min.positive? && confidence.to_f < min
  end
end
