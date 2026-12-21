module Whatsapp
  class AutoCloseJob < ApplicationJob
    queue_as :whatsapp

    def perform
      return if ENV['WHATSAPP_AUTO_CLOSE_ENABLED'] == 'false'

      closed = AutoClose.call
      Rails.logger.info "[Whatsapp::AutoClose] closed=#{closed}" if closed.positive?
    end
  end
end
