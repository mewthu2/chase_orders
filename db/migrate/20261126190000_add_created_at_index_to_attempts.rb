# A lista de Tentativas ordena por created_at: sem índice, o MySQL varria a tabela toda (2,8 milhões de
# linhas, ~28 GB com o XML) e ordenava em disco — a primeira página levava minutos. O índice é criado
# sem travar a tabela (INPLACE/LOCK=NONE do MySQL 8), então pode rodar com o sistema no ar.
class AddCreatedAtIndexToAttempts < ActiveRecord::Migration[8.1]
  def change
    add_index :attempts, :created_at, if_not_exists: true
  end
end
