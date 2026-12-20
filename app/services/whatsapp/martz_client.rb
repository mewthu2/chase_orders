# frozen_string_literal: true

require 'json'
require 'net/http'
require 'timeout'

module Whatsapp
  # Apenas leituras para o painel. A busca da Martz pode devolver outros
  # clientes, por isso quem chama ainda precisa conferir a identidade.
  class MartzClient
    HOST = 'public.martzapis.com.br'
    PER_PAGE = 20
    MAX_PAGES = 3

    class Error < StandardError
      attr_reader :state

      def initialize(state)
        @state = state
        super(state.to_s)
      end
    end

    def initialize(api_key: ENV['MARTZ_API_KEY'])
      @api_key = api_key
    end

    def configured? = @api_key.is_a?(String) && @api_key.present?
    def inspect = "#<#{self.class.name}>"

    def list(resource, **filters)
      raise Error, :unconfigured unless configured?
      raise Error, :incomplete unless allowed?(resource, filters)

      records = {}
      total = nil
      1.upto(MAX_PAGES) do |page|
        response = fetch_page(resource, filters, page)
        total = validate_page!(response, page, total)
        response['data'].each do |row|
          raise Error, :incomplete unless row.is_a?(Hash) && valid_id?(row['id'])

          id = row['id'].to_s.strip
          raise Error, :incomplete if records.key?(id)

          records[id] = row
        end
        return records.values if records.size == total
      end
      raise Error, :incomplete
    end

    private

    def allowed?(resource, filters)
      case resource
      when 'orders', 'customers'
        return valid_id?(filters[:customer_id]) if resource == 'orders' && filters.keys == [:customer_id]

        filters.keys == [:search] && filters[:search].is_a?(String) && filters[:search].present?
      when 'bonus'
        id = filters[:customer_id]
        valid_id?(id) && filters == { customer_id: id, used: false, expired: false }
      end
    end

    def valid_id?(value)
      (value.is_a?(Integer) && value.positive?) || (value.is_a?(String) && value.present?)
    end

    def validate_page!(response, page, previous_total)
      raise Error, :incomplete unless response.is_a?(Hash) && response['data'].is_a?(Array)

      meta = response['meta']
      raise Error, :incomplete unless meta.is_a?(Hash)
      raise Error, :incomplete unless meta.values_at('total', 'per_page', 'current_page', 'last_page').all?(Integer)
      raise Error, :incomplete unless meta['per_page'] == PER_PAGE && meta['current_page'] == page

      total = meta['total']
      raise Error, :incomplete unless total.between?(0, PER_PAGE * MAX_PAGES)
      raise Error, :incomplete if previous_total && total != previous_total

      pages = (total + PER_PAGE - 1) / PER_PAGE
      raise Error, :incomplete unless meta['last_page'] == pages || (total.zero? && meta['last_page'] == 1)
      raise Error, :incomplete unless response['data'].size == [PER_PAGE, total - (page - 1) * PER_PAGE].min

      total
    end

    def fetch_page(resource, filters, page)
      query = URI.encode_www_form(filters.merge(page: page, per_page: PER_PAGE))
      uri = URI::HTTPS.build(host: HOST, path: "/v1/#{resource}", query: query)
      request = Net::HTTP::Get.new(uri)
      request['Accept'] = 'application/json'
      request['X-API-KEY'] = @api_key
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = 2
      http.read_timeout = 3
      http.write_timeout = 2
      http.max_retries = 0
      response = http.request(request)
      case response.code.to_i
      when 200 then JSON.parse(response.body)
      when 401, 403 then raise Error, :restricted
      when 429 then raise Error, :rate_limited
      else raise Error, :error
      end
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout
      raise Error.new(:error), cause: nil
    rescue Error, Timeout::Error
      raise
    rescue StandardError
      # Mensagens e causas da biblioteca HTTP podem incluir a busca ou a chave.
      raise Error.new(:error), cause: nil
    end
  end
end
