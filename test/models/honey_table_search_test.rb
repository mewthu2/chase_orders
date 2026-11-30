require 'test_helper'

# Busca livre das tabelas: texto sem acento/maiúscula e documentos/telefones com ou sem pontuação.
class HoneyTableSearchTest < ActiveSupport::TestCase
  ROWS = [
    { id: 1, n: '911', cliente: 'Joana Dárc', email: 'joana@x.com', doc: '123.456.789-01', fone: '(31) 99999-1234' },
    { id: 2, n: '912', cliente: 'Maria Lima', email: 'maria@y.com', doc: '98.765.432/0001-10', fone: '(11) 3333-4444' }
  ].freeze

  def found(q)
    table = HoneyTable.new(ActionController::Parameters.new(q:), rows: ROWS.dup,
                           cols: [{ k: :n, label: 'N', main: true }, { k: :cliente, label: 'Cliente' }, { k: :email, label: 'E-mail', hide: true },
                                  { k: :doc, label: 'Doc', hide: true }, { k: :fone, label: 'Fone', hide: true }],
                           filters: [{ id: :q, type: :search, label: 'Buscar', cols: %i[n cliente email doc fone] }])
    table.matching.map { |r| r[:id] }
  end

  test 'finds by name, e-mail and order number' do
    assert_equal [1], found('joana darc')
    assert_equal [2], found('maria@y')
    assert_equal [2], found('912')
  end

  test 'finds CPF, CNPJ and phone with or without punctuation' do
    assert_equal [1], found('12345678901')
    assert_equal [1], found('123.456.789-01')
    assert_equal [2], found('98765432000110')
    assert_equal [1], found('31999991234')
    assert_equal [], found('nada aqui')
  end
end
