# NF-e emitida pelo Tiny (site, conta 03, e atacado antigo, conta 02), guardada no Honey com o XML para a tela
# Todas as Notas Fiscais do Financeiro. Só leitura do Tiny: quem grava é o Finance::TinyNotesSync.
class TinyNote < ApplicationRecord
  # pendente = falta baixar; ok = guardado; sem_xml = o Tiny não tem o arquivo; erro = desistiu depois de MAX_XML_ATTEMPTS.
  XML_STATES = %w[pendente ok sem_xml erro].freeze
  MAX_XML_ATTEMPTS = 5

  belongs_to :company, optional: true
  has_one_attached :xml
  has_one_attached :cancel_xml

  # Os mesmos números da FiscalNote: as duas tabelas entram na mesma consulta (Finance::AllNotes).
  enum :status, FiscalNote.statuses.slice('autorizada', 'cancelada')

  validates :xml_state, inclusion: { in: XML_STATES }

  scope :xml_pending, -> { where(xml_state: 'pendente') }

  def xml_available? = xml.attached?
end
