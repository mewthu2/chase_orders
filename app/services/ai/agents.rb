module Ai
  # Os agentes de IA do Honey, listados na tela ADM › Agentes. Hoje há um; um agente novo entra nesta lista
  # com as telas dele (em ação, regras, correções).
  module Agents
    Agent = Struct.new(:key, :name, :short, :description, :icon, :areas, keyword_init: true)

    COMPLETUDE = Agent.new(
      key: 'completude',
      name: 'Agente de Completude de Pedidos - Ajustes logísticos e fiscais',
      short: 'Completude de Pedidos',
      description: 'Destrava sozinho os pedidos que não integram: completa o NCM dos produtos, corrige o CEP que o Correios ' \
                   'recusou e resolve notas rejeitadas pela SEFAZ, seguindo as regras que você define.',
      icon: 'fas fa-robot',
      areas: %w[NCM CEP Nota\ fiscal]
    ).freeze

    ALL = [COMPLETUDE].freeze
  end
end
