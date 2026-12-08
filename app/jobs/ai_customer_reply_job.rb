# Lê a resposta do cliente no WhatsApp ao pedido de confirmação de endereço do agente (Ai::CustomerContact).
class AiCustomerReplyJob < ApplicationJob
  queue_as :whatsapp # fila dedicada: a default (1 por vez) fica horas presa em rotinas longas

  def perform(contact_id)
    contact = AiCustomerContact.find_by(id: contact_id)
    Ai::CustomerContact.read_reply!(contact) if contact
  end
end
