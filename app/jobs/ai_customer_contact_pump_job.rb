# Fila das conversas que o Agente de Completude de Pedidos puxa com os clientes no WhatsApp do suporte:
# manda uma de cada vez, respeitando horário, intervalo e limite do dia (Ai::CustomerContact.pump!), e se
# agenda de novo enquanto houver fila. Um só agendamento e uma só execução por vez (chaves no Redis).
class AiCustomerContactPumpJob < ApplicationJob
  queue_as :whatsapp # fila dedicada: a default (1 por vez) fica horas presa em rotinas longas
  LOCK = 'ai_customer_contact_pump:running'.freeze
  SCHEDULED = 'ai_customer_contact_pump:scheduled'.freeze

  # Agenda a fila, a não ser que ela já esteja agendada.
  def self.kick(wait = 0)
    return unless redis_set(SCHEDULED, ex: wait.to_i + 120)

    set(wait: wait.to_i.seconds).perform_later
  end

  def self.redis_set(key, ex:)
    $redis.set(key, '1', nx: true, ex: ex)
  rescue StandardError
    true # sem Redis (testes): segue sem a trava
  end

  def self.redis_del(key)
    $redis.del(key)
  rescue StandardError
    nil
  end

  def perform
    self.class.redis_del(SCHEDULED)
    return unless self.class.redis_set(LOCK, ex: 5.minutes.to_i)

    begin
      wait = Ai::CustomerContact.pump!
    ensure
      self.class.redis_del(LOCK)
    end
    self.class.kick([wait, 1.minute].max) if wait
  end
end
