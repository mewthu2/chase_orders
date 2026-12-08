# Pedido do site que o agente não conseguiu corrigir sozinho (CEP inexistente): o agente chama o cliente no
# WhatsApp do suporte pedindo para confirmar o endereço e lê a resposta (Ai::CustomerContact). Um por pedido.
class AiCustomerContact < ApplicationRecord
  STATUSES = {
    'aguardando_numero' => ['Na fila para enviar', 'gray', 'fas fa-hourglass-half'],
    'enviado' => ['Aguardando o cliente responder', 'blue', 'fas fa-paper-plane'],
    'respondeu' => ['Cliente respondeu: confira a conversa', 'yellow', 'fas fa-comment-dots'],
    'resolvido' => ['Cliente confirmou e o endereço foi corrigido', 'green', 'fas fa-circle-check'],
    'sem_telefone' => ['Sem telefone com WhatsApp', 'red', 'fas fa-phone-slash'],
    'falhou' => ['A mensagem não saiu', 'red', 'fas fa-triangle-exclamation'],
    'concluido' => ['Concluído: a nota do pedido foi emitida', 'green', 'fas fa-flag-checkered']
  }.freeze
  OPEN = %w[aguardando_numero enviado respondeu].freeze

  belongs_to :ai_fix, optional: true
  belongs_to :conversation, class_name: 'Whatsapp::Conversation', optional: true
  belongs_to :message, class_name: 'Whatsapp::Message', optional: true

  validates :tiny_order_id, presence: true, uniqueness: true
  validates :status, inclusion: { in: STATUSES.keys }

  scope :open, -> { where(status: OPEN) }

  def label = STATUSES.dig(status, 0)
  def tone = STATUSES.dig(status, 1)
  def icon = STATUSES.dig(status, 2)
  def first_name = customer_name.to_s.split.first.to_s.capitalize.presence

  # A conversa desde o pedido de confirmação (o que aparece no painel do agente).
  def thread(limit = 8)
    return [] unless conversation_id && sent_at

    conversation.messages.where('sent_at >= ?', sent_at - 1.minute).order(:sent_at, :id).last(limit)
  end

  def address_text
    a = (address || {}).transform_keys(&:to_s)
    street = [a['endereco'], a['numero']].compact_blank.join(', ')
    [street, a['complemento'].presence, a['bairro'].presence, [a['cidade'], a['uf']].compact_blank.join('/'),
     ("CEP #{a['cep'].to_s.gsub(/\D/, '').sub(/\A(\d{5})(\d{3})\z/, '\1-\2')}" if a['cep'].present?)].compact_blank.join(' - ')
  end
end
