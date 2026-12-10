# Responde uma pergunta do chat com um agente (Ai::Chat#answer!). Fila própria (ai_chat): a default anda uma rotina
# por vez e às vezes fica horas presa; aqui a resposta sai na hora.
class AiChatJob < ActiveJob::Base
  queue_as :ai_chat

  def perform(message_id)
    question = AiChatMessage.find_by(id: message_id)
    return unless question && !question.assistant?
    return if AiChatMessage.where(user_id: question.user_id, agent: question.agent).where('id > ?', question.id).exists? # já respondida

    agent = Ai::Agents.find(question.agent) || Ai::Agents::COMPLETUDE
    agent.chat_class.new(question.user, agent).answer!(question)
  rescue StandardError => e
    Rails.logger.error("[AiChatJob] #{message_id}: #{e.class} #{e.message}")
    question&.user&.ai_chat_messages&.create(role: 'assistant', agent: question.agent, content: "Não consegui responder agora: #{e.message.truncate(200)}")
  end
end
