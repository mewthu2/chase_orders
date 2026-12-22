# Cópia de nota do Tiny feita em 22/12/2026 e que saiu de uso no mesmo dia: Todas as Notas Fiscais só mostra as notas do
# Honey. Nada lê nem grava aqui; o model fica só para apagar os registros junto com os arquivos.
class TinyNote < ApplicationRecord
  has_one_attached :xml
  has_one_attached :cancel_xml
end
