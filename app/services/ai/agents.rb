module Ai
  # Os agentes de IA do Honey, listados na tela ADM › Agentes. Hoje há um; um agente novo entra nesta lista
  # com as telas dele (em ação, regras, correções).
  module Agents
    # screen: a permissão do agente em Perfis e Permissões (Screen). Admin vê todos.
    Agent = Struct.new(:key, :name, :short, :description, :icon, :areas, :screen, keyword_init: true) do
      def can?(user, action = 'V') = user.present? && user.can?(screen, action)
    end

    COMPLETUDE = Agent.new(
      key: 'completude',
      name: 'Agente de Completude de Pedidos - Ajustes logísticos e fiscais',
      short: 'Completude de Pedidos',
      description: 'Destrava sozinho os pedidos que não integram: completa o NCM dos produtos, corrige o CEP que o Correios ' \
                   'recusou e resolve notas rejeitadas pela SEFAZ, seguindo as regras que você define.',
      icon: 'fas fa-robot',
      areas: %w[NCM CEP Nota\ fiscal],
      screen: 'agent_completude'
    ).freeze

    ALL = [COMPLETUDE].freeze

    def self.visible_to(user) = ALL.select { |agent| agent.can?(user) }
    def self.find(key) = ALL.find { |agent| agent.key == key.to_s }
  end
end
