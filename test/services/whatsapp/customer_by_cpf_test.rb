require 'test_helper'

class WhatsappCustomerByCpfTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  CPF = '52998224725'.freeze
  MASKED = '529.982.247-25'.freeze

  setup do
    @customer = Customer.create!(shopify_customer_id: 'wa-cpf-one')
  end

  test 'accepts either format for the checkout fields and keeps distinct profiles selectable' do
    other = Customer.create!(shopify_customer_id: 'wa-cpf-two')
    third = Customer.create!(shopify_customer_id: 'wa-cpf-three')
    order(@customer, 'additional_cpf_cnpj' => CPF)
    order(@customer, 'additional_cpf_cnpj' => MASKED, 'customer_document' => CPF)
    order(other, 'info_document' => " #{MASKED} ")
    order(third, 'customer_document' => CPF)

    [CPF, " #{MASKED} "].each do |input|
      matches = Whatsapp::CustomerByCpf.call(input)
      assert_kind_of ActiveRecord::Relation, matches
      assert_equal [@customer.id, other.id, third.id].sort, matches.order(:id).ids
      refute_includes matches.to_sql, CPF
      refute_includes matches.to_sql, MASKED
      refute_match(/note_attributes|#{CPF}|#{Regexp.escape(MASKED)}/, matches.to_json)
    end
  end

  test 'preserves leading zeroes and ignores blank fallback fields' do
    order(@customer, 'additional_cpf_cnpj' => ' ', 'info_document' => '012.345.678-90')

    assert_equal [@customer.id], Whatsapp::CustomerByCpf.call('01234567890').ids
    assert_empty Whatsapp::CustomerByCpf.call('1234567890')
  end

  test 'requires the full value and the exact document key together on an order linked to that customer' do
    @customer.update!(phone: CPF)
    order(nil, 'additional_cpf_cnpj' => CPF)
    order(@customer, 'additional_cpf_cnpj' => '12345678909', 'customer_phone_number' => CPF)
    order(@customer, 'my_customer_document' => CPF)
    order(@customer, 'info_document' => "0#{CPF}")
    order(@customer, 'customer_document' => "#{CPF}000")
    order(@customer, 'additional_cpf_cnpj' => "CPF: #{MASKED}")
    Order.create!(customer: @customer, note_attributes: nil)

    assert_empty Whatsapp::CustomerByCpf.call(CPF)
  end

  test 'discards an order with conflicting document fields' do
    order(@customer, 'additional_cpf_cnpj' => CPF, 'info_document' => '12345678909')

    assert_empty Whatsapp::CustomerByCpf.call(CPF)
    assert_empty Whatsapp::CustomerByCpf.call('12345678909')
  end

  test 'rejects empty, partial, invalid or malformed CPFs before looking for orders' do
    [nil, ' ', CPF[0, 10], '00000000000', '52998224726', "x#{CPF}", '529-982-247.25', "#{CPF}000"].each do |input|
      refute Whatsapp::CustomerByCpf.valid?(input)
      assert Whatsapp::CustomerByCpf.call(input).none?
    end
  end

  private

  def order(customer, attributes)
    Order.create!(customer: customer, note_attributes: attributes.map { |name, value| { 'name' => name, 'value' => value } })
  end
end
