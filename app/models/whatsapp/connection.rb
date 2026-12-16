module Whatsapp
  class Connection < ApplicationRecord
    encrypts :webhook_token, :qr_data
    has_many :memberships, dependent: :restrict_with_exception
    has_many :users, through: :memberships
    has_many :contacts, dependent: :restrict_with_exception
    has_many :conversations, dependent: :restrict_with_exception
    has_many :messages, dependent: :restrict_with_exception
    has_many :events, dependent: :restrict_with_exception
    has_many :receipts, dependent: :restrict_with_exception
    has_many :automations, class_name: 'Whatsapp::Automation', dependent: :destroy
    validates :name, presence: true, length: { maximum: 80 }
    validates :provider, inclusion: { in: ['evolution'] }
    before_validation on: :create do
      self.instance_key ||= "honey-#{SecureRandom.hex(16)}"
      self.webhook_token ||= SecureRandom.hex(32)
    end

    # Números removidos em Números conectados ficam fora das telas; o histórico deles continua no banco.
    scope :listed, -> { where(removed_at: nil) }

    def self.visible_to(user)
      return none unless user&.active? && user.can_access_screen?('whatsapp_attend')
      return listed if user.admin?
      listed.where(id: Membership.where(user_id: user.id).select(:connection_id))
    end

    def self.administrable_by?(user)
      user&.active? && user.can_access_screen?('whatsapp_manage')
    end

    def gateway = Providers::Evolution.new(self)
    def connected? = enabled? && state == 'connected'
    def current_qr = (qr_data if qr_expires_at&.future? && enabled? && state != 'connected')

    def removed? = removed_at.present?

    # Remover: desliga o número, sai das telas e a instância é apagada da Evolution (ControlJob).
    def remove!
      with_lock do
        update!(removed_at: Time.current, enabled: false, control_action: 'remove', control_version: control_version + 1,
                state: 'disconnecting', qr_data: nil, qr_expires_at: nil)
      end
      Automation.where(connection_id: id, enabled: true).update_all(enabled: false, updated_at: Time.current)
      ControlJob.perform_later(id, control_version)
    end

    def request_control!(action)
      with_lock do
        self.enabled = action != 'disconnect'
        self.control_action = action == 'connect' && %w[connected connecting qr].include?(state) ? 'reconnect' : action
        self.control_version += 1
        self.state = action == 'disconnect' ? 'disconnecting' : 'connecting'
        self.qr_data = self.qr_expires_at = nil if action == 'disconnect'
        save!
      end
      ControlJob.perform_later(id, control_version)
    end
  end
end
