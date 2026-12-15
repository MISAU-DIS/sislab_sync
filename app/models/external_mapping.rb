# frozen_string_literal: true

# One client system's own code for a dictionary entry. Lets a SISLAB or an EMR
# keep the codes it already uses without those codes becoming national facts.
#
# Replaces the old name_mappings table, which mapped text to text and had no
# idea which system the text came from.
#
# A mapping registered for no client in particular is a fact about the system
# as a whole — "mLab calls this indicator 140" — and is published with the entry
# in the dictionary feed, which is how a laboratory still keyed on those codes
# finds the national entry for each of its rows. One registered for a single
# client stays on the node that holds it.
#
# `merged` marks a code whose own entry no longer exists because the catalogue
# keeps that measurement under another code. It translates like any other.
class ExternalMapping < ApplicationRecord
  # `hl7_0490` is not a client but a standard: HL7's table of specimen reject
  # reasons. LOINC has no codes for the reasons themselves — its term for the
  # question, 93048-7, names that table as the list of answers — so the code a
  # reason carries abroad is kept here, beside what the laboratory systems
  # call it.
  HL7_REJECT_REASON = "hl7_0490"

  # The numeric code the Apolo system at the Hospital Central de Maputo gives a
  # test, which an mLab installed there keeps as the test type's `local_id`, or
  # the number a test or panel was given here to be typed the same way (see
  # ApoloCoded). It is a code beside the national one, never in its place:
  # orders, links and the contract stay keyed on `national_code`.
  APOLO = "apolo"

  SYSTEMS = [ "mlab", "emr", "iblis", HL7_REJECT_REASON, APOLO ].freeze

  belongs_to :api_client, optional: true

  validates :system, presence: true, inclusion: { in: SYSTEMS }
  validates :entity_type, presence: true
  validates :entity_uuid, presence: true
  validates :external_code, presence: true
  validates :external_code, uniqueness: { scope: %i[system api_client_id entity_type] }

  scope :for_system, ->(system) { where(system: system) }
  scope :published, -> { where(api_client_id: nil) }
  scope :merged, -> { where(merged: true) }
  scope :own, -> { where(merged: false) }

  # The dictionary record this mapping points at, whatever kind it is.
  def entity
    Dictionary.model_for(entity_type)&.find_by(uuid: entity_uuid)
  end

  # Translate a client's code into the national uuid. A mapping registered for a
  # specific client wins over one registered for the whole system.
  def self.resolve(system:, entity_type:, external_code:, api_client: nil)
    scope = where(system: system, entity_type: entity_type, external_code: external_code)
    scope.find_by(api_client: api_client)&.entity_uuid || scope.find_by(api_client: nil)&.entity_uuid
  end
end
