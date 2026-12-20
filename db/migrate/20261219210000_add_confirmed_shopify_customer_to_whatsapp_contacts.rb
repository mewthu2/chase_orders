class AddConfirmedShopifyCustomerToWhatsappContacts < ActiveRecord::Migration[8.1]
  def change
    # Sem preenchimento retroativo. Vínculos antigos ainda exigem conferência.
    add_column :whatsapp_contacts, :confirmed_shopify_customer_id, :string
  end
end
