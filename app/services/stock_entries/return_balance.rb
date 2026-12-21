module StockEntries
  # Saldo fiscal por linha, separado por ambiente. Uma falha de comunicação ainda
  # pode ter resultado em autorização. Só a rejeição definitiva ou o cancelamento liberam.
  class ReturnBalance
    attr_reader :history, :natures

    def initialize(entry)
      @entry = entry
      @history = entry.supplier_returns.includes(:fiscal_note, :user).order(id: :desc).to_a
      @natures = SupplierReturn.natures(entry.company)
      @used = Hash.new { |h, id| h[id] = Hash.new(0.to_d) }
      history.each do |record|
        note = record.fiscal_note
        next if note.environment != entry.company.environment || note.cancelada? || note.rejeitada?

        record.lines.each do |id, amounts|
          amounts.each { |key, amount| @used[id][key] += amount.to_d }
        end
      end
    end

    def available(item)
      item.quantity - @used[item.id.to_s]['quantity']
    end

    # Ratear o saldo restante evita perder centavos na última peça, mesmo após cancelamentos.
    def share(item, field, original, quantity)
      remaining = original - @used[item.id.to_s][field.to_s]
      (remaining * quantity / available(item)).round(2)
    end

    def revision
      versions = history.map { |r| [r.id, r.fiscal_note.status] }
      rules = natures.map { |n| [n.cache_key_with_version, n.icms_exceptions.map(&:cache_key_with_version)] }
      Digest::SHA256.hexdigest([@entry.id, @entry.xml.blob&.id, @entry.company.environment, versions, rules].to_json)
    end
  end
end
