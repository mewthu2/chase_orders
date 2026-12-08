# Os "Não corrigiu"/"Falhou" que já têm um registro mais novo do mesmo caso (o agente analisou de novo, a equipe
# ou o cliente corrigiu) ou cujo pedido de endereço corrigido já concluiu o acompanhamento passam a "Resolvido
# depois" e os avisos deles no sino ficam lidos. Segura para rodar a qualquer momento.
class SupersedeOldOpenAiFixes < ActiveRecord::Migration[8.1]
  class Fix < ActiveRecord::Base
    self.table_name = 'ai_fixes'
  end

  class Alert < ActiveRecord::Base
    self.table_name = 'ai_alerts'
  end

  OPEN = %w[sem_alteracao falhou].freeze

  def up
    return unless table_exists?(:ai_fixes)

    newest = Fix.group(:kind, :subject).maximum(:id)
    concluded = Fix.where(kind: 'endereco', status: 'aplicada').where.not(payload: nil).select do |f|
      payload = f.payload.is_a?(String) ? (JSON.parse(f.payload) rescue {}) : f.payload
      payload.is_a?(Hash) && (payload['nota_em'].present? || payload['rastreio_em'].present?)
    end.map(&:subject).to_set
    ids = Fix.where(status: OPEN).pluck(:id, :kind, :subject).filter_map do |id, kind, subject|
      id if newest[[kind, subject]] != id || (kind == 'endereco' && concluded.include?(subject))
    end
    return if ids.empty?

    Alert.where(ai_fix_id: ids, read_at: nil).update_all(read_at: Time.current) if table_exists?(:ai_alerts)
    Fix.where(id: ids).update_all(status: 'superado', updated_at: Time.current)
  end

  def down; end
end
