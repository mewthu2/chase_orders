require 'test_helper'

class AttemptCustomerNameTest < ActiveSupport::TestCase
  test 'reads the customer name from the stored params' do
    attempt = Attempt.new(params: { invoice: '1', nome: 'Camilla Covello', fone: '11' }.inspect)
    assert_equal 'Camilla Covello', attempt.customer_name
  end

  test 'keeps accents and quotes of the name' do
    attempt = Attempt.new(params: { nome: 'Loja "Zé" Ção #1' }.inspect)
    assert_equal 'Loja "Zé" Ção #1', attempt.customer_name
  end

  test 'understands the newer hash inspect format too' do
    assert_equal 'Joana Dárc', Attempt.new(params: '{invoice: "1", nome: "Joana Dárc"}').customer_name
  end

  test 'is nil without params or name' do
    assert_nil Attempt.new.customer_name
    assert_nil Attempt.new(params: { nome: '' }.inspect).customer_name
  end

  test 'customer_info brings the contact fields used by the search' do
    params = { nome: 'Ana', email: 'ana@x.com', cpf_cnpj: '12345678901', fone: '(31) 99999-1234', cidade: 'BH', uf: 'MG', numero_ecommerce: '#1050', itens: [{ nome: 'Item' }] }.inspect
    info = Attempt.new(params:).customer_info
    assert_equal({ nome: 'Ana', email: 'ana@x.com', documento: '12345678901', fone: '(31) 99999-1234', cidade: 'BH/MG', ecommerce: '#1050' }, info)
  end
end
