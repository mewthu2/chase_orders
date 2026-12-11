# Responde uma pergunta do chat com um agente: roda o grafo do chat (Ai::Graphs::ChatGraph) no worker dos agentes
# (processo próprio no Heroku; fila ai_chat), sem disputar com as rotinas de pedido.
class AiChatJob < ActiveJob::Base
  queue_as :ai_chat

  def perform(message_id)
    question = AiChatMessage.find_by(id: message_id)
    return unless question && !question.assistant?
    return if AiChatMessage.where(user_id: question.user_id, agent: question.agent).where('id > ?', question.id).exists? # já respondida
    return if AiRun.exists?(subject: question) # a tarefa já começou (retoma pelo AiRunJob)

    agent = Ai::Agents.find(question.agent) || Ai::Agents::COMPLETUDE
    agent.chat_class.new(question.user, agent).answer!(question)
  rescue StandardError => e
    Rails.logger.error("[AiChatJob] #{message_id}: #{e.class} #{e.message}")
    question&.user&.ai_chat_messages&.create(role: 'assistant', agent: question.agent, content: "Não consegui responder agora: #{e.message.truncate(200)}")
  end
end
