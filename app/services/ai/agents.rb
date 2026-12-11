module Ai
  # Os agentes de IA do Honey, listados na tela Geral › Agentes. Um agente novo entra nesta lista; o chat dele usa
  # a classe em `chat` (Ai::Chat é o do Agente de Completude).
  module Agents
    # screen: a permissão do agente em Perfis e Permissões (Screen). Admin vê todos.
    # admin_only: só admins veem (agente ainda sem permissão própria).
    # chat: classe do chat; chat_hint: o texto abaixo de "Converse com este agente"; suggestions: atalhos de pergunta.
    Agent = Struct.new(:key, :name, :short, :description, :icon, :areas, :screen, :admin_only, :chat, :chat_hint, :suggestions,
                       keyword_init: true) do
      def can?(user, action = 'V')
        return false if user.blank?
        return user.admin? if admin_only

        user.can?(screen, action)
      end

      def chat? = chat != false
      def chat_class = chat? ? (chat || 'Ai::Chat').constantize : nil
      def config = AiAgentConfig.for(key)
    end

    COMPLETUDE = Agent.new(
      key: 'completude',
      name: 'Agente de Completude de Pedidos - Ajustes logísticos e fiscais',
      short: 'Completude de Pedidos',
      description: 'Destrava sozinho os pedidos que não integram: completa o NCM dos produtos, corrige o CEP que o Correios ' \
                   'recusou e resolve notas rejeitadas pela SEFAZ, seguindo as regras que você define.',
      icon: 'fas fa-robot',
      areas: %w[NCM CEP Nota\ fiscal],
      screen: 'agent_completude',
      chat_hint: 'Pergunte o que quiser, principalmente sobre os pedidos parados. Ele consulta tudo do pedido e do cliente no ' \
                 'Honey, no Tiny, na Shopify e no Correios Log e resume. Só consulta, não altera nada.',
      suggestions: ['Quais pedidos estão parados agora?', 'O que precisa de alguém hoje?', 'Resuma o que você fez hoje', 'Tem algum erro novo nas filas?']
    ).freeze

    # Chave "estoque" mantida (as conversas já gravadas continuam com ela).
    ESTOQUE = Agent.new(
      key: 'estoque',
      name: 'Agente Especialista do Honey - Estoque e movimentações',
      short: 'Especialista do Honey',
      description: 'Sabe tudo do Honey: telas, fluxos, regras e dados. Especialista em estoque: saldo nos Correios Log02 (B2B) e Log03 ' \
                   '(B2C) descontando os pedidos ainda não criados lá, escadinha de reservas, lojas físicas, histórico de cada SKU, ' \
                   'entradas, retiradas, correções, transferências e vendas. Monta planilha e PDF.',
      icon: 'fas fa-boxes-stacked',
      areas: %w[Log02 Log03 Lojas Reservas Movimentações Telas\ e\ regras Planilha\ e\ PDF],
      admin_only: true,
      chat: 'Ai::StockChat',
      chat_hint: 'Pergunte qualquer coisa do Honey, principalmente de estoque e movimentações. Ele consulta o Correios Log e a Shopify ' \
                 'na hora, o banco do Honey (só leitura) e o manual das telas e, se você pedir, devolve em planilha (Excel/CSV) ou PDF. ' \
                 'Por enquanto só admins veem.',
      suggestions: ['Estoque do Correios 02 (B2B) descontando os pedidos ainda não criados lá, em planilha',
                    'Quanto posso vender no atacado do TAI-1435?',
                    'Histórico completo do SKU LEG-1754-M',
                    'Quais SKUs falharam na última sincronização com o site?',
                    'Como faço uma transferência entre lojas?']
    ).freeze

    # Atendimento do WhatsApp: decide a resposta de cada mensagem de cliente nas automações (Whatsapp::Agent).
    # Não tem chat aqui; os comandos e instruções ficam em WhatsApp › Automações.
    WHATSAPP = Agent.new(
      key: 'whatsapp',
      name: 'Agente de Atendimento - WhatsApp',
      short: 'Atendimento WhatsApp',
      description: 'Lê cada mensagem de cliente nas automações do WhatsApp, consulta pedido, rastreio e produto quando precisa e ' \
                   'responde, finaliza ou deixa para a equipe, seguindo os comandos ensinados.',
      icon: 'fab fa-whatsapp',
      areas: %w[Atendimento Pedidos Rastreio Trocas],
      screen: 'whatsapp_manage',
      chat: false
    ).freeze

    ALL = [COMPLETUDE, ESTOQUE, WHATSAPP].freeze

    def self.visible_to(user) = ALL.select { |agent| agent.can?(user) }
    def self.find(key) = ALL.find { |agent| agent.key == key.to_s }
  end
end
