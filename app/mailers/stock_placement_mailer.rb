# E-mail de agendamento da entrada no Correios (Colocação de estoque): uma nota do fornecedor, uma nota de remessa
# por lado (Log02 = estoque 002, Log03 = 003), com o DANFE e o XML de cada remessa autorizada em anexo. Sai pelo botão do
# painel. Sai de work1@chasebrasil.com (STOCK_SCHEDULING_FROM; o domínio está verificado no SES). Destinatários em
# STOCK_SCHEDULING_EMAILS e cópia em STOCK_SCHEDULING_CC (vírgula); respostas vão para STOCK_SCHEDULING_REPLY_TO.
class StockPlacementMailer < ApplicationMailer
  layout false

  RECIPIENTS = 'correioslogmais@correios.com.br,Matheusgregorio@correios.com.br,work2@chasebrasil.com'.freeze
  CC = 'work1@chasebrasil.com'.freeze
  FROM = 'Chase Brasil <work1@chasebrasil.com>'.freeze
  REPLY_TO = 'work2@chasebrasil.com'.freeze

  def self.list(value) = value.to_s.split(',').map(&:strip).reject(&:blank?)
  def self.recipients = list(ENV.fetch('STOCK_SCHEDULING_EMAILS', RECIPIENTS))
  def self.cc = list(ENV.fetch('STOCK_SCHEDULING_CC', CC))
  def self.reply_to = ENV.fetch('STOCK_SCHEDULING_REPLY_TO', REPLY_TO)
  def self.from = ENV.fetch('STOCK_SCHEDULING_FROM', FROM)

  def scheduling
    @entry = params[:entry]
    to = params[:to].presence || self.class.recipients
    cc = params.key?(:to) ? [] : self.class.cc
    @sender = params[:user]
    @greeting = self.class.greeting
    @lines = self.class.lines(@entry)
    @lines.each do |line|
      xml = line[:note].xml.download
      name = "remessa-#{line[:destination]}-NF#{line[:note].number}"
      attachments["DANFE-#{name}.pdf"] = { mime_type: 'application/pdf', content: Nfe::Danfe.new(xml).render }
      attachments["XML-#{name}.xml"] = { mime_type: 'application/xml', content: xml }
    end
    mail(from: self.class.from, to: to, cc: cc.presence, reply_to: self.class.reply_to,
         subject: "#{params[:subject_prefix]}Agendamento Entrada de Produtos - NF #{@entry.number} - #{@entry.supplier_name.to_s.squish}")
  end

  # Um bloco por lado com nota de remessa autorizada, na ordem 002, 003.
  def self.lines(entry)
    StockPlacement::SIDES.keys.filter_map do |side|
      note = entry.placement(side)&.authorized_note or next
      { destination: side.delete_prefix('log').rjust(3, '0'), note: note,
        origin: "NF #{entry.number}", supplier: entry.supplier_name.to_s.squish, remessa: note.number.to_s.rjust(6, '0') }
    end
  end

  def self.greeting(now = Time.current)
    if now.hour < 12 then 'Bom dia'
    elsif now.hour < 18 then 'Boa tarde'
    else 'Boa noite'
    end
  end
end
