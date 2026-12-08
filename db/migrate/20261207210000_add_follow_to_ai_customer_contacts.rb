# Acompanhamento do pedido depois que o cliente confirma o endereço (até o código de rastreio) e
# número de tentativas de envio. Segura para rodar a qualquer momento.
class AddFollowToAiCustomerContacts < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_customer_contacts, :send_tries, :integer, default: 0, null: false unless column_exists?(:ai_customer_contacts, :send_tries)
    add_column :ai_customer_contacts, :follow_stage, :string unless column_exists?(:ai_customer_contacts, :follow_stage)
    add_column :ai_customer_contacts, :tracking_code, :string unless column_exists?(:ai_customer_contacts, :tracking_code)
    add_column :ai_customer_contacts, :followed_at, :datetime unless column_exists?(:ai_customer_contacts, :followed_at)
  end
end
