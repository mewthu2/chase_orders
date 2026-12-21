class CreateWhatsappSettings < ActiveRecord::Migration[8.1]
  def change
    create_table :whatsapp_settings do |t|
      t.boolean :auto_close_enabled, null: false, default: true
      t.timestamps
    end
  end
end
