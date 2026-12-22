module Finance
  # Traz para o Honey as notas emitidas pelo Tiny (só leitura): primeiro a lista de cada mês, do mais novo ao mais
  # antigo, depois o XML de cada nota (e o evento de cancelamento). Pode parar e recomeçar: o que já veio fica gravado.
  class TinyNotesSync
    class Error < StandardError; end
    class RateLimited < Error; end
    class Stopped < Error; end

    ACCOUNTS = {
      '03' => { token: 'TOKEN_TINY3_PRODUCTION', cnpj: '25405327000336' },
      '02' => { token: 'TOKEN_TINY2_PRODUCTION', cnpj: '25405327000255' }
    }.freeze
    FIRST_MONTH = Date.new(2023, 1, 1)
    # O Tiny aceita 120 chamadas por minuto por conta, divididas com as rotinas dos pedidos: aqui no máximo ~40.
    PAUSE = 1.5
    RATE_LIMIT_WAIT = 65
    MAX_WAITS = 5
    XML_BATCH = 100
    # Situações com valor fiscal. 8 = nota de fornecedor só registrada no Tiny, que não tem o XML dela.
    SITUATIONS = { '6' => 'autorizada', '7' => 'autorizada', '8' => 'autorizada', '3' => 'cancelada' }.freeze
    REGISTERED = '8'.freeze
    EMPTY = /não retornou registros/i
    LIMIT_CODES = %w[6 11].freeze
    NETWORK_ERRORS = [SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, HTTParty::Error].freeze
    # Tantas falhas seguidas são o Tiny fora do ar, não as notas: para e deixa para a próxima rodada.
    MAX_FAILURES_IN_A_ROW = 15

    def self.months(today = Date.current)
      (0..).lazy.map { |i| today.beginning_of_month << i }.take_while { |m| m >= FIRST_MONTH }.to_a
    end

    # Meses a ler: os nunca lidos, o atual (de hora em hora) e o anterior (uma vez por dia, pelos cancelamentos).
    def self.due_months(now = Time.current)
      listed = TinyNoteMonth.all.to_h { |m| [[m.account, m.month], m.listed_at] }
      current = now.to_date.beginning_of_month
      months(now.to_date).flat_map { |month| ACCOUNTS.keys.map { |account| [account, month] } }.select do |key|
        at = listed[key] or next true
        age = { current => 1.hour, (current << 1) => 1.day }[key.last]
        age && at < now - age
      end
    end

    def self.due? = due_months.any? || TinyNote.xml_pending.exists?

    # O que a tela mostra enquanto as notas chegam.
    def self.progress
      states = TinyNote.group(:xml_state).count
      with_file = states.values_at('ok', 'pendente', 'erro').compact.sum
      { months: TinyNoteMonth.where.not(listed_at: nil).count, months_total: months.size * ACCOUNTS.size,
        ok: states['ok'].to_i, total: with_file, failed: states['erro'].to_i }
    end

    def initialize(pause: PAUSE)
      @pause = pause
      @failures = 0
      @companies = Company.pluck(:cnpj, :id).to_h { |cnpj, id| [cnpj.to_s.gsub(/\D/, ''), id] }
    end

    # Uma conta com problema (ex.: token revogado) não segura a outra; o erro dela sobe no fim.
    def call
      errors = {}
      loop do
        self.class.due_months.each do |account, month|
          next if errors.key?(account)

          list_month(account, month)
        rescue Error, *NETWORK_ERRORS => e
          errors[account] = e
        end
        batch = TinyNote.xml_pending.where.not(account: errors.keys).order(:xml_attempts, issued_at: :desc, id: :desc).limit(XML_BATCH).to_a
        break if batch.empty?

        batch.each { |note| fetch_xml(note) }
      end
      raise Error, errors.values.map(&:message).join(' | ') if errors.any?
    end

    def list_month(account, month)
      page = pages = 1
      seen = 0
      while page <= pages
        body = search(account, month, page)
        pages = body['numero_paginas'].to_i
        notes = Array(body['notas_fiscais']).map { |n| n['nota_fiscal'] }
        notes.each { |n| save(account, n) }
        seen += notes.size
        page += 1
      end
      TinyNoteMonth.find_or_initialize_by(account: account, month: month).update!(notes_count: seen, listed_at: Time.current)
    end

    def fetch_xml(note)
      body = request('OBTER_XML_NOTA_FISCAL', note.account, id: note.tiny_id, formato: 'string').body.to_s.dup.force_encoding('UTF-8')
      xml = body[%r{<xml_nfe>(.*?)</xml_nfe>}m, 1].to_s.strip
      if xml.empty?
        message = body[%r{<erro>(.*?)</erro>}m, 1] || 'O Tiny não devolveu o XML.'
        raise RateLimited, message if limited?(body[%r{<codigo_erro>(\d+)</codigo_erro>}, 1])

        return failed(note, message)
      end
      cancel = body[%r{<xml_cancelamento>(.*?)</xml_cancelamento>}m, 1].to_s.strip
      store(note, xml, cancel)
    rescue RateLimited, Stopped
      raise
    rescue Error, *NETWORK_ERRORS => e
      failed(note, "#{e.class}: #{e.message}")
    end

    private

    def search(account, month, page)
      response = request('NOTAS_FISCAIS_PESQUISA', account, formato: 'json', pagina: page,
                                                            dataInicial: month.strftime('%d/%m/%Y'), dataFinal: month.end_of_month.strftime('%d/%m/%Y'))
      body = JSON.parse(response.body)['retorno']
      return body if body['status'] == 'OK'

      message = Array(body['erros']).filter_map { |e| e['erro'] }.join('; ')
      return { 'numero_paginas' => 0 } if message.match?(EMPTY)

      raise Error, "Tiny (conta #{account}, #{month.strftime('%m/%Y')}): #{message.presence || body['codigo_erro']}"
    rescue JSON::ParserError
      raise Error, "Tiny (conta #{account}, #{month.strftime('%m/%Y')}): resposta inválida (HTTP #{response&.code})"
    end

    # Uma chamada ao Tiny no ritmo combinado; se ele disser que passou do limite, espera e tenta de novo.
    def request(url, account, **query)
      waits = 0
      begin
        sleep(@pause) if @pause.positive?
        response = HTTParty.get(ENV.fetch(url), query: { token: ENV.fetch(ACCOUNTS.fetch(account)[:token]), **query }, timeout: 40)
        raise RateLimited, 'limite de chamadas do Tiny' if response.code == 429 || limited?(error_code(response.body))
        raise Error, "Tiny respondeu HTTP #{response.code}" unless response.code == 200

        response
      rescue RateLimited
        raise if (waits += 1) > MAX_WAITS

        sleep(RATE_LIMIT_WAIT) if @pause.positive?
        retry
      end
    end

    def error_code(body) = body.to_s.first(400)[/codigo_erro(?:>|"\s*:\s*"?)(\d+)/, 1]
    def limited?(code) = LIMIT_CODES.include?(code.to_s)

    def save(account, data)
      status = SITUATIONS[data['situacao'].to_s] or return
      registered = data['situacao'].to_s == REGISTERED
      note = TinyNote.find_or_initialize_by(account: account, tiny_id: data['id'])
      # Cancelada depois de guardada: busca de novo, agora com o evento de cancelamento.
      refetch = note.new_record? || note.status != status
      note.assign_attributes(status: status, number: data['numero'].to_i, series: data['serie'].to_i, access_key: data['chave_acesso'].presence,
                             order_number: data['numero_ecommerce'].presence, customer_name: data['nome'].to_s.first(255), total_value: data['valor'].to_d)
      if note.new_record?
        note.company_id = @companies[ACCOUNTS[account][:cnpj]]
        note.issued_at = Time.zone.strptime(data['data_emissao'], '%d/%m/%Y')
        note.kind = first_kind(account, data, registered)
      end
      note.assign_attributes(xml_state: registered ? 'sem_xml' : 'pendente', xml_attempts: 0, xml_error: nil) if refetch
      note.save! if note.changed?
    end

    # Tipo provisório, até o XML chegar com a natureza e o CFOP.
    def first_kind(account, data, registered)
      return 'compra' if registered
      return 'devolucao' if data['tipo'] == 'E'
      return 'site' if account == '03' && data['numero_ecommerce'].present?

      'outras'
    end

    def store(note, xml, cancel)
      xml = %(<?xml version="1.0" encoding="UTF-8"?>\n#{xml}) unless xml.start_with?('<?xml')
      doc = Nokogiri::XML(xml)
      doc.remove_namespaces!
      return failed(note, 'O XML veio sem a nota.') unless doc.at_xpath('//infNFe')

      key = doc.at_xpath('//infNFe')['Id'].to_s.delete_prefix('NFe').presence || note.access_key
      note.xml.attach(FiscalNote.uploaded_xml(xml, "NFe#{key}.xml"))
      note.cancel_xml.attach(FiscalNote.uploaded_xml(cancel, "NFe#{key}-cancelamento.xml")) if cancel.present?
      cfops = doc.xpath('//det/prod/CFOP').map(&:text).uniq
      issued = doc.at_xpath('//ide/dhEmi')&.text
      note.update!(access_key: key, issued_at: issued ? Time.zone.parse(issued) : note.issued_at, kind: kind_of(note.account, doc, cfops),
                   operation_nature: doc.at_xpath('//ide/natOp')&.text, cfop_summary: cfops.join(', ').first(255),
                   protocol: doc.at_xpath('//protNFe//nProt')&.text, payment_method: doc.at_xpath('//pag//tPag')&.text,
                   xml_state: 'ok', xml_error: nil)
      @failures = 0
    end

    SALE = %w[101 102 103 104 105 106 107 108 109 110 401 402 403 404 405].freeze
    TRANSFER = %w[151 152 153 155 156 408 409 552 557].freeze
    RETURN = %w[201 202 203 204 208 209 410 411 503 553].freeze

    def kind_of(account, doc, cfops)
      issuer = doc.at_xpath('//emit/CNPJ')&.text
      endings = cfops.map { |c| c.last(3) }
      return 'compra' unless ACCOUNTS.values.any? { |a| a[:cnpj].first(8) == issuer.to_s.first(8) }
      return 'devolucao' if doc.at_xpath('//ide/finNFe')&.text == '4' || (endings & RETURN).any?
      return 'transferencia' if (endings & TRANSFER).any?
      return account == '03' ? 'site' : 'sale' if (endings & SALE).any?
      return 'remessa' if endings.any? { |e| e.between?('901', '934') }

      'outras'
    end

    def failed(note, message)
      attempts = note.xml_attempts + 1
      note.update!(xml_attempts: attempts, xml_error: message.first(255), xml_state: attempts >= TinyNote::MAX_XML_ATTEMPTS ? 'erro' : 'pendente')
      raise Stopped, "#{@failures} notas seguidas sem XML. Última resposta: #{message}" if (@failures += 1) >= MAX_FAILURES_IN_A_ROW
    end
  end
end
