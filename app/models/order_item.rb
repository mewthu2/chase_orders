class OrderItem < ApplicationRecord
  # Callbacks
  # Associacoes
  belongs_to :order
  # Custom Shopify lines and newly introduced SKUs may have no local product yet.
  belongs_to :product, optional: true
  validates :product, presence: true, unless: -> { shopify_line_item_id.to_s.match?(/\A[1-9]\d*\z/) }
  # Validacoes

  # Escopos
  # Metodos estaticos
  # Metodos publicos
  # Metodos GET
  # Metodos SET

  # Nota: os metodos somente utilizados em callbacks ou utilizados somente por essa
  #       propria classe deverao ser privados (remover essa anotacao)
end
