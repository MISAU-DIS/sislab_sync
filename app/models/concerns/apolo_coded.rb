# frozen_string_literal: true

# An entry a laboratory orders by typing a short number: a test or a panel.
#
# The number is the one the Apolo system gives a test, or one the country chose
# where Apolo has none. Kept as a published external code rather than a column:
# it travels in `external_codes` like an mLab id, and a laboratory reading the
# feed finds it where it finds every other system's.
#
# Tests and panels are typed into the same search, so one number names one
# entry across both.
module ApoloCoded
  extend ActiveSupport::Concern

  MODELS = %w[TestType TestPanel].freeze

  # The entry that has `code`, other than the one with uuid `except`.
  def self.holder_of(code, except: nil)
    models = MODELS.map(&:constantize).index_by(&:entity_type)

    entity_type, uuid = ExternalMapping.published
                                       .where(system: ExternalMapping::APOLO, entity_type: models.keys,
                                              external_code: code)
                                       .where.not(entity_uuid: except.to_s)
                                       .pick(:entity_type, :entity_uuid)
    uuid && models.fetch(entity_type).find_by(uuid: uuid)
  end

  included do
    validate :apolo_code_is_usable

    after_save :write_apolo_code
  end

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

  def apolo_code_is_usable
    return unless apolo_code_changed? && @apolo_code

    unless @apolo_code.match?(/\A[1-9]\d*\z/)
      errors.add(:apolo_code, :not_a_positive_integer)
      return
    end

    holder = ApoloCoded.holder_of(@apolo_code, except: uuid)
    return if holder.nil?

    errors.add(:apolo_code, :taken_by, code: holder.national_code, name: holder.name)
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
