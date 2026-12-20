module Whatsapp
  class CustomerByCpf
    # O checkout grava pares nome/valor em cada pedido. Só vale o documento
    # daquele pedido, e todos os campos de documento preenchidos devem concordar.
    MATCHING_DOCUMENT = <<~SQL.freeze
      JSON_TYPE(orders.note_attributes) = 'ARRAY' AND (
        SELECT MIN(CASE WHEN SHA2(TRIM(doc.attr_value), 256) IN (?) THEN 1 ELSE 0 END)
        FROM JSON_TABLE(orders.note_attributes, '$[*]' COLUMNS (
          attr_name VARCHAR(64) PATH '$.name',
          attr_value TEXT PATH '$.value'
        )) AS doc
        WHERE CAST(doc.attr_name AS BINARY) IN ('additional_cpf_cnpj', 'info_document', 'customer_document')
          AND TRIM(doc.attr_value) <> ''
      ) = 1
    SQL

    def self.valid?(raw)
      value = raw.to_s.strip
      value.match?(/\A(?:\d{11}|\d{3}\.\d{3}\.\d{3}-\d{2})\z/) && Nfe::Cnpj.valid_cpf?(value)
    end

    def self.call(raw)
      return Customer.none unless valid?(raw)

      digits = Nfe::Cnpj.digits(raw)
      masked = digits.sub(/(\d{3})(\d{3})(\d{3})(\d{2})/, '\1.\2.\3-\4')
      # Evita expor o CPF em texto claro no SQL e nos logs de consulta.
      hashes = [digits, masked].map { |value| Digest::SHA256.hexdigest(value) }
      # O JOIN mantém o JSON_TABLE correlacionado ao pedido no MySQL 8.
      Customer.joins(:orders).where(MATCHING_DOCUMENT, hashes).distinct
    end
  end
end
