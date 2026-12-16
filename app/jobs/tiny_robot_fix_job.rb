# Nota pendente recusada pelo Tiny por endereço ("O campo "Bairro" não foi preenchido") e com a correção já no Honey
# (AddressCorrection em espera): o robô de tela (TinyWebRobot) preenche o campo na nota, o Honey confere pela API que
# gravou e emite. Sem sessão do Tiny, ou se a tela falhar, o pedido continua no botão "Já corrigi no Tiny" e o
# problema vira aviso no sino.
#
# Fila própria (capsule tiny_robot no worker principal): o Chrome é pesado e não pode segurar as rotinas de pedido.
class TinyRobotFixJob < ActiveJob::Base
  queue_as :tiny_robot

  # O mesmo pedido não volta para o robô antes disso (a emissão roda várias vezes por hora).
  RETRY_AFTER = 6.hours
  TOKEN = 'TOKEN_TINY3_PRODUCTION'.freeze
  # Coluna da correção => campo do cliente na nota pela API (nota.fiscal.obter).
  API_FIELDS = { bairro: :bairro, endereco: :endereco, numero: :numero, complemento: :complemento }.freeze
  SOURCE = 'robo_tiny'.freeze

  # O robô sabe corrigir este caso? (sessão colada e campo que a tela aceita)
  def self.fixable?(correction)
    TinyWebRobot.configured? && correction&.awaiting_tiny_fix? && values_for(correction).present?
  end

  def self.values_for(correction)
    column = AddressCorrection::FIELDS[correction.failing_field.to_s]
    value = column && correction[column].presence
    column && value && TinyWebRobot::FIELDS.key?(column) ? { column => value } : {}
  end

  # Enfileira no máximo uma vez a cada RETRY_AFTER por pedido. Devolve true se enfileirou.
  def self.enqueue_for(correction)
    return false unless fixable?(correction)
    return false unless $redis.set("tiny_robot:tried:#{correction.id}", '1', nx: true, ex: RETRY_AFTER.to_i)

    perform_later(correction.id)
    true
  rescue StandardError => e
    Rails.logger.warn("[TinyRobotFixJob] não enfileirou a correção #{correction&.id}: #{e.class} #{e.message}")
    false
  end

  def perform(correction_id)
    correction = AddressCorrection.find_by(id: correction_id)
    return unless correction&.awaiting_tiny_fix?

    attempt = Attempt.where(kinds: :create_correios_order, status: :success, tiny_order_id: correction.tiny_order_id)
                     .where.not(id_nota_fiscal: nil).order(:id).last
    return unless attempt

    values = self.class.values_for(correction)
    return if values.empty?

    robot = TinyWebRobot.new
    robot.fix_invoice!(attempt.id_nota_fiscal, values)
    TinyWebRobot.session_ok!
    check_saved!(attempt.id_nota_fiscal, values)

    text = values.map { |column, value| "#{AddressCorrection::FIELDS.key(column)} \"#{value}\"" }.join(', ')
    AiFix.log!(kind: 'fila', status: 'aplicada', subject: subject(correction), source: SOURCE, record: correction,
               summary: "Robô do Tiny: preencheu #{text} na nota #{attempt.id_nota_fiscal} do pedido Tiny #{correction.tiny_order_id} " \
                        'e mandou emitir de novo.',
               field_changes: values.map { |column, value| { campo: column.to_s, antes: nil, depois: value } },
               payload: { nota: attempt.id_nota_fiscal, passos: robot.log })
    # A emissão pela API: com sucesso, libera a espera (InvoiceEmissionAddressHold#release_hold_if_any).
    InvoiceEmitionsJob.perform_now('one', attempt)
  rescue TinyWebRobot::SessionExpired => e
    TinyWebRobot.session_lost!(e.message)
    # Sessão nova pode chegar antes das 6h: o pedido volta para o robô na próxima rodada depois de colada.
    $redis.del("tiny_robot:tried:#{correction_id}")
  rescue TinyWebRobot::Error, Ferrum::Error => e
    failed!(correction, attempt, e, robot)
  end

  private

  def subject(correction) = "Emissão da nota (site) · pedido Tiny #{correction.tiny_order_id}"

  # A tela pode "salvar" sem gravar (campo que outro script apaga, por exemplo): confere pela API.
  def check_saved!(invoice_id, values)
    nota = Tiny::Invoices.obtain_invoice(invoice_id, ENV.fetch(TOKEN))
    missing = values.reject { |column, value| nota&.dig(:cliente, API_FIELDS.fetch(column)).to_s.strip == value.to_s.strip }
    return if missing.empty?

    raise TinyWebRobot::Error, "o Tiny salvou a tela, mas a nota continua sem #{missing.keys.join(', ')} pela API."
  end

  def failed!(correction, attempt, error, robot)
    AiFix.log!(kind: 'fila', status: 'falhou', subject: subject(correction), source: SOURCE, record: correction,
               summary: "O robô do Tiny não conseguiu corrigir a nota #{attempt&.id_nota_fiscal} do pedido Tiny " \
                        "#{correction.tiny_order_id}: #{error.message.to_s.truncate(300)} #{correction.fix_instructions} " \
                        'Corrija no Tiny e clique em "Já corrigi no Tiny". O robô tenta de novo em 6 horas.',
               payload: { nota: attempt&.id_nota_fiscal, erro: error.message.to_s.truncate(500), passos: robot&.log }.compact)
  end
end
