# O "chegou ao rastreio" era gravado como uma correção nova (source acompanhamento, aplicada) e duplicava a
# linha em Correções. Passa a ficar na própria correção do endereço (payload rastreio/rastreio_em).
# Segura para rodar a qualquer momento (sem registros: não faz nada).
class MergeTrackingFollowIntoAiFixes < ActiveRecord::Migration[8.1]
  class Fix < ActiveRecord::Base
    self.table_name = 'ai_fixes'
  end

  def up
    Fix.where(source: 'acompanhamento', status: 'aplicada').find_each do |follow|
      code = follow.summary.to_s[/\(([A-Z]{2}\d{9}[A-Z]{2})\)/, 1]
      Fix.where(kind: 'endereco', status: 'aplicada', subject: follow.subject, source: %w[ia equipe cliente]).find_each do |fix|
        payload = fix.payload.is_a?(Hash) ? fix.payload : {}
        fix.update_columns(payload: payload.merge('rastreio' => code, 'rastreio_em' => follow.created_at.iso8601))
      end
      follow.delete
    end
  end

  def down; end
end
