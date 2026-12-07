module ApplicationCable
  # WebSocket só para quem está logado (sessão do Devise). Os canais do Turbo ainda conferem o nome assinado do stream.
  class Connection < ActionCable::Connection::Base
    identified_by :current_user

    def connect
      self.current_user = env['warden']&.user || reject_unauthorized_connection
    end
  end
end
