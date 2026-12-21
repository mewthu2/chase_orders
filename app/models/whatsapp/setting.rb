module Whatsapp
  class Setting < ApplicationRecord
    GLOBAL_ID = 1

    def self.auto_close_paused_by_server?
      ENV['WHATSAPP_AUTO_CLOSE_ENABLED'] == 'false'
    end

    def self.auto_close_enabled?(lock: false)
      return false if auto_close_paused_by_server?

      # Sem preferência salva, manter o comportamento anterior à criação do controle.
      where(id: GLOBAL_ID).lock(lock).pick(:auto_close_enabled) != false
    end

    def self.set_auto_close!(enabled)
      upsert({ id: GLOBAL_ID, auto_close_enabled: enabled })
    end
  end
end
