module Whatsapp
  module Phone
    def self.normalize(value)
      digits = value.to_s.gsub(/\D/, '')
      digits = "55#{digits}" if [10, 11].include?(digits.length) && !value.to_s.start_with?('+')
      digits.match?(/\A[1-9]\d{7,14}\z/) ? "+#{digits}" : nil
    end
    # Comparação estrita com o checkout. Nunca use só o sufixo, nem complete o DDD.
    def self.checkout_numbers(value)
      raw = value.to_s.strip
      return [] unless raw.match?(/\A\+?[\d\s().-]+\z/)

      digits = raw.gsub(/\D/, '')
      international = raw.start_with?('+', '00')
      digits = digits.delete_prefix('00') if raw.start_with?('00')
      unless international
        digits = digits[1..] if digits.match?(/\A0[1-9]\d{9,10}\z/)
        digits = "55#{digits}" if [10, 11].include?(digits.length)
      end
      return [] unless digits.match?(/\A[1-9]\d{7,14}\z/)
      return international ? [digits] : [] unless digits.start_with?('55')
      return [] unless digits.match?(/\A55[1-9][1-9](?:9\d{8}|[2-9]\d{7})\z/)

      # O nono dígito não transforma um telefone fixo em celular.
      return [digits] if digits.length == 13 && digits[5] < '6'

      br_variants("#{digits}@s.whatsapp.net").map { |jid| jid.split('@').first }
    end

    def self.individual_jid?(jid) = jid.to_s.match?(/\A[1-9]\d{4,20}(?::\d+)?@(s\.whatsapp\.net|lid)\z/)
    # Grupo: "120363...@g.us" (novo) ou "5511999999999-1600000000@g.us" (antigo). Status e canais ficam de fora.
    def self.group_jid?(jid) = jid.to_s.match?(/\A[1-9]\d{4,25}(?:-\d{6,15})?@g\.us\z/)
    def self.chat_jid?(jid) = individual_jid?(jid) || group_jid?(jid)
    def self.equivalent_jid?(left, right)
      return true if left == right
      a, b = [left, right].map { |jid| from_jid(jid)&.delete_prefix('+') }
      return false unless a && b && a.start_with?('55') && b.start_with?('55')
      [a, b].map { |n| n.length == 13 && n[4] == '9' ? n[0, 4] + n[5..] : n }.uniq.one?
    end
    # Celular do Brasil com e sem o nono dígito é a mesma conta no WhatsApp ("5585997669677" e "558597669677").
    # Devolve o JID e a outra forma, para achar o contato que já existe.
    def self.br_variants(jid)
      return [jid] unless jid.to_s.end_with?('@s.whatsapp.net')
      number = jid.split('@').first
      return [jid] unless number.match?(/\A55\d{10,11}\z/)
      other = if number.length == 13 && number[4] == '9' then number[0, 4] + number[5..]
              elsif number.length == 12 && number[4].between?('6', '9') then "#{number[0, 4]}9#{number[4..]}"
              end
      other ? [jid, "#{other}@s.whatsapp.net"] : [jid]
    end
    def self.from_jid(jid)
      return unless jid.to_s.end_with?('@s.whatsapp.net')
      normalize("+#{jid.split('@').first.split(':').first}")
    end
  end
end
