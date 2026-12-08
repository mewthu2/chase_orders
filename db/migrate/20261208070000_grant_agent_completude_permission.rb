# O Agente de Completude de Pedidos ganhou permissão própria (Screen agent_completude: Ver, Editar, Executar).
# Antes o Em ação e as Correções seguiam a permissão de Notas Fiscais: os perfis que tinham Ver/Executar lá
# continuam com o mesmo acesso ao agente. Segura para rodar a qualquer momento (não tira nada de ninguém).
class GrantAgentCompletudePermission < ActiveRecord::Migration[8.1]
  class Permission < ActiveRecord::Base
    self.table_name = 'screen_permissions'
  end

  def up
    return unless table_exists?(:screen_permissions)

    Permission.where(screen_key: 'fiscal_notes').where('actions LIKE ?', '%V%').find_each do |old|
      letters = old.actions.to_s.chars & %w[V X]
      perm = Permission.find_or_initialize_by(profile_id: old.profile_id, screen_key: 'agent_completude')
      merged = (perm.actions.to_s.chars | letters)
      perm.actions = %w[V E X].select { |l| merged.include?(l) }.join
      perm.save! if perm.changed?
    end
  end

  def down; end
end
