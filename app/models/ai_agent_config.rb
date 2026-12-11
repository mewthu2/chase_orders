# Configuração de um agente (uma linha por agente, criada na primeira leitura). Fica tudo numa tela só:
# Agentes › Configuração. O liga/desliga do Agente de Completude continua em AiAgentSetting (é o das correções
# automáticas) e esta classe só repassa.
class AiAgentConfig < ApplicationRecord
  MODELS = [['gpt-4.1 (recomendado)', 'gpt-4.1'], ['gpt-4.1-mini (mais barato e rápido)', 'gpt-4.1-mini'], ['gpt-4o', 'gpt-4o'],
            ['o4-mini (raciocina mais)', 'o4-mini']].freeze
  # Modelo quando a tela fica em "Padrão".
  DEFAULT_MODELS = { 'completude' => 'gpt-4.1', 'estoque' => 'gpt-4.1', 'whatsapp' => 'gpt-4.1-mini' }.freeze

  # Valores iniciais por agente (o resto vem do banco: 8 passos, 8 consultas). O Completude executa as ações dos
  # superpoderes direto, sem pedir aprovação (decisão do dono; dá para ligar em Agentes › Configuração).
  DEFAULTS = { 'completude' => { require_approval: false }, 'estoque' => { max_tool_rounds: 12 },
               'whatsapp' => { max_tool_rounds: 3, max_steps: 1 } }.freeze

  validates :agent, presence: true, uniqueness: true
  validates :max_steps, numericality: { only_integer: true, in: 1..30 }
  validates :max_tool_rounds, numericality: { only_integer: true, in: 1..30 }

  def self.for(agent)
    key = agent.respond_to?(:key) ? agent.key : agent.to_s
    find_or_create_by!(agent: key) { |c| c.assign_attributes(DEFAULTS.fetch(key, {})) }
  rescue ActiveRecord::StatementInvalid
    new(agent: key) # tabela ainda não criada (migração pendente): valores padrão
  rescue ActiveRecord::RecordNotUnique
    find_by!(agent: key)
  end

  def self.model_for(agent) = self.for(agent).effective_model

  def default_model
    case agent
    when 'completude' then AiAgentSetting.current.model.presence || ENV['AI_DOCTOR_MODEL'].presence || DEFAULT_MODELS['completude']
    when 'whatsapp' then ENV['OPENAI_MODEL'].presence || DEFAULT_MODELS['whatsapp']
    else DEFAULT_MODELS.fetch(agent, 'gpt-4.1')
    end
  end

  def effective_model = model.presence || default_model

  def on?
    return false unless Ai::OpenAi.configured?
    return AiAgentSetting.current.enabled && ENV['AI_DOCTOR'] != 'off' if agent == 'completude'

    enabled
  end
end
