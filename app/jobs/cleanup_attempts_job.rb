# Limpeza diária das tentativas (Heroku Scheduler). Cada rodada das rotinas grava uma tentativa por pedido, e o
# envio de XML guarda a nota inteira em cada uma: sem limpeza a tabela passou de 2 milhões de linhas e 29 GB.
#
# Sai:
# 1. o que não deu certo (inclusive sem status) há mais de 7 dias, que é o que as telas e o agente olham;
# 2. a espera normal do Correios no XML ("indisponível para faturamento ou já faturado") há mais de 1 dia, menos a
#    última de cada pedido;
# 3. o XML enviado com sucesso mais de uma vez para o mesmo pedido, há mais de 7 dias, menos o último.
#
# O último sucesso de cada pedido NUNCA sai: é ele que impede as rotinas de criar, faturar ou enviar de novo.
#
# Apaga em lotes e para em MAX_RUNTIME, porque a fila default tem uma thread só; se sobrou, continua em RESUME_IN.
class CleanupAttemptsJob < ApplicationJob
  include SingleRun
  runs_one_at_a_time

  KEEP_FAILURES = 7.days
  KEEP_WAITING = 1.day
  BATCH = 1_000
  ORDERS_PER_QUERY = 50
  MAX_RUNTIME = 3.minutes
  RESUME_IN = 15.minutes

  queue_as :default

  def perform
    @deadline = monotonic + MAX_RUNTIME
    @deleted = Hash.new(0)
    finished = catch(:out_of_time) do
      delete_old_failures
      delete_repeated_waiting
      delete_repeated_xml
      true
    end
    Rails.logger.info("CleanupAttemptsJob: excluídas #{@deleted.to_a.map { |k, n| "#{k}=#{n}" }.join(' ').presence || 'nenhuma'}#{' (continua)' unless finished}")
    # retry_job mantém o job_id: a trava do SingleRun passa de "rodando" para "na fila".
    retry_job(wait: RESUME_IN) unless finished
  rescue StandardError => e
    AiFix.log!(kind: 'fila', status: 'falhou', subject: 'Limpeza das tentativas antigas', summary: "A limpeza parou: #{e.class}: #{e.message}")
    raise
  end

  private

  # Por tipo e status, para usar o índice (kinds, status, created_at). nil é listado: "status != success" ignora NULL.
  def delete_old_failures
    cutoff = KEEP_FAILURES.ago
    [*Attempt.kinds.values, nil].product([*Attempt.statuses.except('success').values, nil]).each do |kind, status|
      delete_in_batches(:falhas, Attempt.where(kinds: kind, status: status).where(created_at: ..cutoff))
    end
  end

  def delete_repeated_waiting
    last_ids = Attempt.where(kinds: :send_xml, status: Attempt.statuses.values + [nil]).where('created_at > ?', KEEP_FAILURES.ago)
                      .where.not(order_correios_id: nil).group(:order_correios_id).maximum(:id)
    # Uma leitura só (sem o XML): em lotes ordenados por id o MySQL relia todas as tentativas de XML a cada lote.
    rows = Attempt.where(kinds: :send_xml, status: %i[error fail], created_at: ..KEEP_WAITING.ago).where.not(order_correios_id: nil)
                  .pluck(:id, :order_correios_id, :message, :error)
    ids = rows.filter_map { |id, order_id, message, error| id if id < last_ids.fetch(order_id, 0) && Ai::QueueDoctor.waiting?(message.presence || error) }
    ids.each_slice(BATCH) { |slice| delete_ids(:espera, slice) }
  end

  def delete_repeated_xml
    sent = Attempt.where(kinds: :send_xml, status: :success).where.not(order_correios_id: nil)
    cutoff = KEEP_FAILURES.ago
    sent.group(:order_correios_id).having('COUNT(*) > 1').maximum(:id).each_slice(ORDERS_PER_QUERY) do |slice|
      delete_in_batches(:xml_repetido, sent.where(order_correios_id: slice.map(&:first), created_at: ..cutoff).where.not(id: slice.map(&:last)))
    end
  end

  def delete_in_batches(label, scope)
    loop do
      ids = scope.limit(BATCH).pluck(:id)
      delete_ids(label, ids)
      break if ids.size < BATCH
    end
  end

  def delete_ids(label, ids)
    @deleted[label] += Attempt.where(id: ids).delete_all if ids.any?
    throw :out_of_time if monotonic > @deadline
  end

  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end
