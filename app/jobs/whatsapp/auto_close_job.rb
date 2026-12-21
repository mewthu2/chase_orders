module Whatsapp
  class AutoCloseJob < ApplicationJob
    queue_as :whatsapp

    def perform
      closed = AutoClose.call
      Rails.logger.info "[Whatsapp::AutoClose] closed=#{closed}" if closed.positive?
    end
  end
end
