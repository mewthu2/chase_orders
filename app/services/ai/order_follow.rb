module Ai
  # Acompanha um pedido do site depois que o endereço foi corrigido (pelo agente, pela equipe ou pelo cliente no
  # WhatsApp), etapa por etapa, até a nota emitida: com a nota, o endereço não volta mais a travar o pedido e o
  # caso termina. Todas as tentativas ficam em Attempt com o tiny_order_id (indexado).
  #
  #   Ai::OrderFollow.new(tiny_order_id).steps    # [{ key:, label:, done:, at:, error: }]
  #   Ai::OrderFollow.new(tiny_order_id).current  # etapa que falta (nil: nota emitida, concluído)
  class OrderFollow
    STEPS = [
      ['create_correios_order', 'Pedido criado no Correios', 'fa-box'],
      ['emission_invoice', 'Nota emitida', 'fa-file-invoice']
    ].freeze
    # Etapa falhando há mais tempo que isso (desde que a anterior terminou): avisa a equipe.
    STUCK_AFTER = 2.hours

    def initialize(tiny_order_id)
      @tiny_order_id = tiny_order_id.to_s
    end

    def attempts
      @attempts ||= Attempt.where(tiny_order_id: @tiny_order_id.to_i, kinds: STEPS.map(&:first))
                           .order(:id).select(:id, :kinds, :status, :error, :message, :tracking, :created_at).to_a
    end

    def steps
      @steps ||= begin
        previous_done_at = nil
        STEPS.map do |key, label, icon|
          mine = attempts.select { |a| a.kinds == key }
          success = mine.find { |a| a.status == 'success' }
          failing = success ? [] : mine.select { |a| %w[error fail].include?(a.status) && (previous_done_at.nil? || a.created_at >= previous_done_at) }
          step = { key:, label:, icon:, done: success.present?, at: success&.created_at, tries: failing.size,
                   error: failing.last && (failing.last.message.presence || failing.last.error).to_s.split(' Corrija').first.truncate(220),
                   failing_since: failing.first&.created_at }
          previous_done_at = success&.created_at
          step
        end
      end
    end

    def current = steps.find { |s| !s[:done] }
    # Código de rastreio, quando já existe (o acompanhamento termina antes, na nota).
    def tracking
      @tracking ||= Attempt.where(tiny_order_id: @tiny_order_id.to_i, kinds: :get_tracking, status: :success)
                           .where.not(tracking: [nil, '']).order(:id).last&.tracking
    end
    def done? = current.nil?

    def stuck?
      step = current
      step && step[:failing_since] && step[:failing_since] < STUCK_AFTER.ago
    end
  end
end
