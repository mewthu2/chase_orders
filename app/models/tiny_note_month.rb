# Mês já lido de uma conta do Tiny (Finance::TinyNotesSync): evita ler de novo os meses fechados.
class TinyNoteMonth < ApplicationRecord
  validates :month, uniqueness: { scope: :account }
end
