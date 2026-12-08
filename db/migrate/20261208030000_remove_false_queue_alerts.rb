# O corretor de filas abriu casos "Não corrigiu" para pedidos que só estavam esperando os Correios: no envio do
# XML a mensagem "indisponível para faturamento ou já faturado" vem intercalada com "Nenhuma tag prod" (o Tiny
# devolve o XML vazio). Apaga esses casos e os avisos deles. Segura para rodar a qualquer momento.
class RemoveFalseQueueAlerts < ActiveRecord::Migration[8.1]
  class Fix < ActiveRecord::Base
    self.table_name = 'ai_fixes'
  end

  class Alert < ActiveRecord::Base
    self.table_name = 'ai_alerts'
  end

  class Try < ActiveRecord::Base
    self.table_name = 'attempts'
  end

  def up
    return unless table_exists?(:ai_fixes)

    send_xml = 1 # Attempt.kinds[:send_xml]
    ids = Fix.where(kind: 'fila', status: 'sem_alteracao').where('subject LIKE ?', 'Envio do XML%').select do |fix|
      tiny_order_id = fix.subject[/pedido Tiny (\d+)/, 1]
      tiny_order_id && Try.where(kinds: send_xml, tiny_order_id: tiny_order_id)
                          .where('message LIKE ?', '%para%faturamento ou j%faturado%').exists?
    end.map(&:id)
    return if ids.empty?

    Alert.where(ai_fix_id: ids).delete_all if table_exists?(:ai_alerts)
    Fix.where(id: ids).delete_all
  end

  def down; end
end
