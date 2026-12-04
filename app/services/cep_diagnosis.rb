require 'erb'

# Os Correios recusam a criação do pedido com HTTP 400 e corpo vazio, sem dizer o motivo. Na prática
# isso é CEP que não existe na base deles (ex.: CEP geral "84300-000" de cidade que já tem CEP por rua).
# Esta classe confere o CEP no ViaCEP (e na BrasilAPI) e monta a explicação que fica gravada na tentativa
# e aparece nas telas (Criação de Pedidos, Funil, Tentativas), com os CEPs certos da rua quando encontra.
#
#   CepDiagnosis.call(cep: '84300000', logradouro: 'Rua Machadinho', numeroEndereco: '1717', cidade: 'Tibagi', uf: 'PR')
#   # => #<Result data_error=true, text="CEP 84300-000 não existe nos Correios ...">
#
# Devolve nil quando não deu para consultar (APIs fora do ar): aí o motivo fica desconhecido.
class CepDiagnosis
  VIACEP = 'https://viacep.com.br/ws'.freeze
  BRASILAPI = 'https://brasilapi.com.br/api/cep/v2'.freeze
  TIMEOUT = 8
  MAX_SUGGESTIONS = 4
  STREET_TYPES = AddressDataFixer::STREET_TYPES
  HOW_TO_FIX = 'Corrija o endereço da entrega no Tiny (ou em "Corrigir endereço", nas Tentativas); o sistema tenta criar de novo sozinho.'.freeze

  # data_error: o problema é um dado do pedido (vira "Erro de dado" nas telas).
  Result = Struct.new(:text, :data_error, keyword_init: true)

  def self.call(address) = new(address).call

  def initialize(address)
    a = address.to_h.transform_keys(&:to_s)
    @raw_cep = a['cep'].to_s.strip
    @cep = @raw_cep.gsub(/\D/, '')
    @street = a['logradouro'].presence || a['endereco'].to_s
    @number = a['numeroEndereco'].presence || a['numero'].to_s
    @city = a['cidade'].to_s.strip
    @district = a['bairro'].to_s.strip
    @uf = a['uf'].to_s.strip.upcase
  end

  def call
    if @cep.size != 8
      return Result.new(data_error: true, text: "CEP \"#{@raw_cep.presence || 'vazio'}\" inválido: precisa ter 8 números. #{HOW_TO_FIX}")
    end

    case cep_exists?
    when true
      Result.new(data_error: false,
                 text: "Os Correios recusaram o pedido sem dizer o motivo (HTTP 400 sem resposta). O CEP #{formatted(@cep)} existe; " \
                       'confira rua, número, cidade e UF da entrega no Tiny.')
    when false
      Result.new(data_error: true, text: not_found_text)
    end
  end

  private

  def formatted(cep) = cep.to_s.gsub(/\D/, '').sub(/\A(\d{5})(\d{3})\z/, '\1-\2')

  def plain(text) = I18n.transliterate(text.to_s).downcase.squish

  def place = [@city.presence, @uf.presence].compact.join('/')

  # true: existe; false: não existe; nil: não deu para saber.
  # Quem decide é o ViaCEP, que segue a base dos Correios. A BrasilAPI ainda guarda CEPs gerais de cidade
  # que os Correios desativaram (ex.: 84300-000), então ela só é usada quando o ViaCEP não responde.
  def cep_exists?
    via = get("#{VIACEP}/#{@cep}/json/")
    if via.is_a?(Hash)
      return false if via['erro'].present?
      return true if via['cep'].present?
    end

    brasil = get("#{BRASILAPI}/#{@cep}", not_found: :missing)
    return true if brasil.is_a?(Hash) && brasil['cep'].present?
    return false if brasil == :missing

    nil
  end

  def not_found_text
    text = "CEP #{formatted(@cep)} não existe nos Correios#{" (#{place})" if place.present?}."
    likely, others = suggestions
    if likely.any?
      text += " CEP provável para #{@street.strip}, #{@number.presence || 's/n'}: #{likely.map { |r| describe(r) }.join(' ou ')}."
    elsif others.any?
      text += " CEPs de #{@street.strip} em #{place}: #{others.first(MAX_SUGGESTIONS).map { |r| describe(r) }.join('; ')}."
    else
      text += " Não achei a rua \"#{@street.strip}\" em #{place.presence || 'cidade não informada'} perto desse CEP: confira também a cidade."
    end
    "#{text} #{HOW_TO_FIX}"
  end

  def describe(row)
    detail = [row['bairro'].presence, row['complemento'].presence].compact.join(', ')
    detail.present? ? "#{formatted(row['cep'])} (#{detail})" : formatted(row['cep'])
  end

  # [CEPs que batem com o número, todos os CEPs da rua na cidade].
  def suggestions
    street = @street.sub(/\s*,.*\z/, '').sub(STREET_TYPES, '').strip
    return [[], []] if street.size < 3 || @uf.size != 2 || @city.size < 3

    url = "#{VIACEP}/#{ERB::Util.url_encode(@uf)}/#{ERB::Util.url_encode(@city)}/#{ERB::Util.url_encode(street)}/json/"
    rows = Array(get(url)).select { |r| r.is_a?(Hash) && r['cep'].present? }
    rows = rows.select { |r| r['unidade'].blank? }.presence || rows
    # Mesma região do CEP digitado: uma rua de mesmo nome em outra cidade (ex.: cidade errada) não serve.
    rows = rows.select { |r| r['cep'].to_s.gsub(/\D/, '').first(3) == @cep.first(3) }
    number = @number.to_s[/\d+/]&.to_i
    likely = number ? rows.select { |r| number_fits?(r['complemento'].to_s, number) } : []
    likely = rows if likely.empty? && rows.size == 1
    same_district = likely.select { |r| plain(r['bairro']) == plain(@district) }
    likely = same_district if same_district.any?
    [likely.first(2), rows]
  end

  # Complemento do ViaCEP para trechos de rua: "até 281 - lado ímpar", "de 283 ao fim - lado par",
  # "de 952/953 a 3113/3114". Sem faixa nenhuma, o CEP vale para a rua toda.
  def number_fits?(complement, number)
    c = complement.downcase
    return false if c.include?('lado ímpar') && number.even?
    return false if c.include?('lado par') && number.odd?

    if (m = c.match(%r{\bde\s+(\d+)(?:/\d+)?\s+a\s+(\d+)(?:/(\d+))?}))
      return number.between?(m[1].to_i, (m[3] || m[2]).to_i)
    end
    return number >= m[1].to_i if (m = c.match(%r{\bde\s+(\d+)(?:/\d+)?\s+ao\s+fim}))
    return number <= (m[2] || m[1]).to_i if (m = c.match(%r{\baté\s+(\d+)(?:/(\d+))?}))

    true
  end

  def get(url, not_found: nil)
    response = HTTParty.get(url, timeout: TIMEOUT, headers: { 'Accept' => 'application/json' })
    return not_found if not_found && response.code == 404
    return nil unless response.success?

    JSON.parse(response.body)
  rescue StandardError => e
    Rails.logger.warn("[CepDiagnosis] #{url}: #{e.message}")
    nil
  end
end
