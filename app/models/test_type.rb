# frozen_string_literal: true

# A test that can be ordered. Carries the specimens it accepts, the indicators
# it reports and, for cultures, the organisms it can isolate.
class TestType < ApplicationRecord
  include DictionaryEntry

  self.national_code_prefix = "TT"

  SEXES = %w[Both M F].freeze

  belongs_to :department, optional: true

  has_many :test_type_specimen_types, dependent: :destroy
  has_many :specimen_types, through: :test_type_specimen_types

  has_many :test_type_indicators, -> { order(:position) }, dependent: :destroy, inverse_of: :test_type
  has_many :indicators, through: :test_type_indicators

  has_many :test_type_organisms, dependent: :destroy
  has_many :organisms, through: :test_type_organisms

  has_many :test_panel_test_types, dependent: :destroy
  has_many :test_panels, through: :test_panel_test_types

  validates :performed_on_sex, inclusion: { in: SEXES }
  validate :apolo_code_is_usable

  after_save :write_apolo_code

  def self.delta_includes
    super + [ :department, :specimen_types, :indicators, :organisms ]
  end

  # The test's code in Apolo, if it has one. Kept as a published external code
  # rather than a column: it travels in `external_codes` like an mLab id, and a
  # laboratory reading the feed finds it where it finds every other system's.
  def apolo_code
    return @apolo_code if defined?(@apolo_code)

    apolo_mapping&.external_code
  end

  # Blank removes the code. Leading zeros and spaces are dropped, so "070" and
  # "70" are the same code rather than two.
  def apolo_code=(value)
    text = value.to_s.strip
    text = text.sub(/\A0+(?=\d)/, "") if text.match?(/\A\d+\z/)
    @apolo_code = text.presence
  end

  def apolo_code_changed?
    defined?(@apolo_code) && @apolo_code != apolo_mapping&.external_code
  end

  private

  def apolo_mapping
    ExternalMapping.published.own.find_by(system: ExternalMapping::APOLO, entity_type: self.class.entity_type,
                                          entity_uuid: uuid)
  end

  # Apolo numbers its tests, and one number names one test.
  def apolo_code_is_usable
    return unless apolo_code_changed? && @apolo_code

    unless @apolo_code.match?(/\A[1-9]\d*\z/)
      errors.add(:apolo_code, :not_a_positive_integer)
      return
    end

    holder = ExternalMapping.published
                            .where(system: ExternalMapping::APOLO, entity_type: self.class.entity_type,
                                   external_code: @apolo_code)
                            .where.not(entity_uuid: uuid).pick(:entity_uuid)
    return if holder.nil?

    other = TestType.find_by(uuid: holder)
    errors.add(:apolo_code, :taken_by, code: other&.national_code, name: other&.name)
  end

  # The code travels inside the entry, so the entry has to move for a
  # laboratory to hear of it, even when nothing else on it changed.
  def revision_worthy_change?
    super || apolo_code_changed?
  end

  def write_apolo_code
    return unless apolo_code_changed?

    held = ExternalMapping.published.where(system: ExternalMapping::APOLO, entity_type: self.class.entity_type,
                                           entity_uuid: uuid)
    held.destroy_all

    if @apolo_code
      ExternalMapping.create!(system: ExternalMapping::APOLO, entity_type: self.class.entity_type,
                              entity_uuid: uuid, external_code: @apolo_code, external_name: name)
    end

    remove_instance_variable(:@apolo_code)
    external_mappings.reset
  end
end
