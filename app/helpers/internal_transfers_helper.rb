module InternalTransfersHelper
  TRANSFER_STATUS_PILLS = {
    'aguardando_aprovacao' => 'status-pill--preparando_envio approval-pending-pill', 'reprovada' => 'status-pill--inactive',
    'aberto' => '', 'em_andamento' => '', 'concluida' => 'status-pill--active', 'cancelada' => 'status-pill--inactive'
  }.freeze
  SHIPMENT_STATUS_PILLS = {
    'aberto' => '', 'reservado' => '', 'enviado' => '', 'recebido' => 'status-pill--active', 'cancelado' => 'status-pill--inactive'
  }.freeze
  ITEM_STATUS_LABELS = {
    'pending' => ['Pendente', ''], 'reserved' => ['Reservado', ''], 'received' => ['Recebido', 'status-pill--active'],
    'failed' => ['Falhou', 'status-pill--inactive'], 'cancelled' => ['Cancelado', 'status-pill--inactive']
  }.freeze

  def transfer_status_pill(transfer)
    content_tag(:span, transfer.overall_status_label, class: "status-pill #{TRANSFER_STATUS_PILLS[transfer.overall_status]}".strip)
  end

  def shipment_status_pill(shipment)
    content_tag(:span, shipment.status_label, class: "status-pill #{SHIPMENT_STATUS_PILLS[shipment.status]}".strip)
  end

  def status_pill_for_item(item)
    label, css = ITEM_STATUS_LABELS.fetch(item.status)
    content_tag(:span, label, class: "status-pill #{css}".strip)
  end

  def action_needed_badge(transfer)
    return unless transfer.my_action_needed?(current_user, approver_ids: internal_transfer_approver_ids)

    content_tag(:span, 'Aguardando sua ação', class: 'badge bg-warning text-dark action-needed-badge')
  end

  # Lido uma vez por requisição (a lista chama para cada linha).
  def internal_transfer_approver_ids
    @internal_transfer_approver_ids ||= InternalTransferApprover.user_ids
  end

  # Quem gerencia a loja de origem (ou admin) pode reservar/enviar aquela remessa.
  def can_manage_origin?(shipment)
    current_user.admin? || current_user.can_access_location?(shipment.origin_location.slug)
  end

  # Quem gerencia a loja de destino (ou admin) pode receber.
  def can_manage_destination?(transfer)
    current_user.admin? || current_user.can_access_location?(transfer.destination_location.slug)
  end

  # O que a remessa está esperando, para quem não tem o botão daquela etapa (a loja de destino enquanto a
  # origem reserva e envia, a origem enquanto o destino recebe). Quem tem o botão não precisa do aviso.
  def shipment_waiting_text(shipment)
    transfer = shipment.internal_transfer
    origin = shipment.origin_location.name
    destination = transfer.destination_location.name
    return if transfer.approval_reprovada? || shipment.cancelado? || shipment.recebido?

    if transfer.approval_pendente?
      { icon: 'fa-hourglass-half', text: safe_join(['Aguardando aprovação. Depois dela, ', tag.strong(origin), ' reserva as peças, emite a nota e envia.']) }
    elsif shipment.reservable? && !can_manage_origin?(shipment)
      { icon: 'fa-lock', text: safe_join(['Aprovada. Aguardando ', tag.strong(origin), ' reservar as peças. Depois ela emite a nota de transferência e envia; a nota e o rastreio aparecem aqui.']) }
    elsif shipment.sendable? && !can_manage_origin?(shipment)
      { icon: 'fa-file-invoice', text: safe_join(['Peças reservadas. Aguardando ', tag.strong(origin), ' emitir a nota de transferência e enviar. A nota (com o DANFE) e o código de rastreio aparecem aqui assim que ela enviar.']) }
    elsif shipment.enviado? && !can_manage_destination?(transfer)
      { icon: 'fa-truck-fast', text: safe_join(['Enviada. Aguardando ', tag.strong(destination), ' confirmar o recebimento.']) }
    elsif shipment.enviado?
      { icon: 'fa-truck-fast', text: safe_join(['A caminho. Quando as peças chegarem, clique em ', tag.strong('Recebido'), ' para creditar o estoque de ', tag.strong(destination), '.']) }
    end
  end

  # Cancelar: quem gerencia a origem (ou admin) sempre pode; quem pediu só enquanto está aberta.
  def can_cancel_shipment?(shipment)
    can_manage_origin?(shipment) || (shipment.aberto? && shipment.internal_transfer.requested_by_id == current_user.id)
  end
end
