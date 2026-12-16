# Regra compartilhada pelos jobs de emissão de nota (B2C e B2B).
#
# O Tiny recusa a nota quando um campo do endereço da nota está vazio ("O campo "Bairro" não foi
# preenchido..."). Se o Honey já tem a correção desse pedido, ela não chega à nota (a API do Tiny
# não altera nota), então em vez de repetir o erro a cada execução o pedido fica aguardando a
# correção da nota no Tiny, com uma mensagem dizendo exatamente o que digitar. Com a sessão do Tiny
# colada no Honey, o robô de tela (TinyRobotFixJob) preenche o campo e emite sozinho.
module InvoiceEmissionAddressHold
  extend ActiveSupport::Concern

  ADDRESS_FIELD_ERROR = /O campo "(#{AddressCorrection::FIELDS.keys.join('|')})" não foi preenchido ou está inválido/i

  NOTA_EDIT_URL = 'https://erp.tiny.com.br/notas_fiscais#edit/'.freeze

  ALREADY_SENT_ERROR = 'Nota Fiscal localizada, porém apenas notas pendentes ou rejeitadas podem ser enviadas'.freeze

  private

  # Pedidos que a emissão automática deve pular.
  def held_tiny_order_ids
    AddressCorrection.awaiting_tiny_fix.pluck(:tiny_order_id)
  end

  # Pedido em espera que o robô do Tiny ainda não tentou nas últimas horas: manda para ele (no máximo uma vez a cada
  # TinyRobotFixJob::RETRY_AFTER). Cobre também os que já estavam em espera antes de a sessão ser colada.
  def send_held_to_robot(att)
    TinyRobotFixJob.enqueue_for(AddressCorrection.for(att.tiny_order_id))
  end

  # A nota do pedido em espera já foi autorizada direto no Tiny (corrigida e emitida lá)?
  def authorized_in_tiny?(att)
    att.id_nota_fiscal.present? && Tiny::Invoices.authorized?(Tiny::Invoices.obtain_invoice(att.id_nota_fiscal, ENV.fetch('TOKEN_TINY3_PRODUCTION')))
  rescue StandardError => e
    Rails.logger.warn("[InvoiceEmissionAddressHold] nota #{att.id_nota_fiscal}: #{e.message}")
    false
  end

  # Depois de uma emissão com erro: se for erro de endereço e houver correção com valor para o
  # campo, coloca o pedido em espera e troca a mensagem da tentativa. Devolve true se colocou.
  def hold_on_address_error(attempt, att, error_text)
    matched = error_text.to_s[ADDRESS_FIELD_ERROR, 1]
    field = AddressCorrection::FIELDS.keys.find { |name| name.casecmp?(matched.to_s) }
    return false unless field

    correction = AddressCorrection.for(att.tiny_order_id)
    value = correction&.value_for(field)
    return false unless value

    correction.hold!(error_text)
    attempt.update(message: hold_message(field, value, att.id_nota_fiscal))
    TinyRobotFixJob.enqueue_for(correction)
    true
  end

  # Emissão bem-sucedida: se o pedido estava aguardando correção, libera.
  def release_hold_if_any(att)
    correction = AddressCorrection.for(att.tiny_order_id)
    correction.release! if correction&.awaiting_tiny_fix?
  end

  # Status e mensagem da tentativa de emissão a partir do erro devolvido pelo Tiny. ALREADY_SENT_ERROR
  # vem para qualquer nota que não esteja pendente nem rejeitada, inclusive enquanto ainda está em
  # processamento na SEFAZ (e pode voltar para pendente). Por isso só conta como emitida se a nota
  # estiver autorizada; senão a emissão é tentada de novo na próxima execução.
  def emission_error_result(error_message, att, token)
    return [:error, error_message] unless error_message == ALREADY_SENT_ERROR

    nota = Tiny::Invoices.obtain_invoice(att.id_nota_fiscal, token)
    return [:success, error_message] if Tiny::Invoices.authorized?(nota)

    [:error, "Nota ainda não autorizada no Tiny (situação: #{nota&.dig(:descricao_situacao) || 'desconhecida'})"]
  end

  def hold_message(field, value, invoice_id)
    url = "#{ENV.fetch('TINY_NOTA_FISCAL_URL', NOTA_EDIT_URL)}#{invoice_id}"
    robot = TinyWebRobot.configured? && TinyWebRobot::FIELDS.key?(AddressCorrection::FIELDS[field])
    "O Tiny recusou o endereço da nota (campo \"#{field}\"). Correção do Honey: #{field} \"#{value}\". " +
      (robot ? 'O robô do Tiny vai preencher e emitir sozinho; se não conseguir, avisa no sino. ' : '') +
      "Corrija a nota no Tiny (#{url}) e clique em \"Já corrigi no Tiny\"."
  end
end
