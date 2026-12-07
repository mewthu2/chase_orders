# Lê a resposta do cliente no WhatsApp ao pedido de confirmação de endereço do agente (Ai::CustomerContact).
class AiCustomerReplyJob < ApplicationJob
  queue_as :default

  def perform(contact_id)
    contact = AiCustomerContact.find_by(id: contact_id)
    Ai::CustomerContact.read_reply!(contact) if contact
  end
end
