# frozen_string_literal: true

module Dictionary
  # Gives the tests of a national node that is already running the Apolo codes
  # the catalogue carries.
  #
  # Dictionary::Seed loads them on a new node. A node seeded before the
  # catalogue had them must not be seeded again just for these — a second seed
  # overwrites every field the catalogue carries, and a dictionary that has
  # moved on by hand would lose those edits — so this adds the codes and
  # nothing else.
  #
  # Each test is found by the mLab id it was created from, or failing that by
  # its exact name. Every test that gains a code takes a new revision, which is
  # what carries the code to the local nodes and on to their laboratories on
  # their next pull.
  #
  # Nothing is overwritten. A test that already has a different Apolo code, or
  # a code that already belongs to another test, is reported and left alone:
  # both mean somebody decided otherwise on this node, and only a person can
  # tell which of the two is right.
  #
  # Re-runnable: a test that already has its code is reported as such and not
  # touched again.
  class ApoloCodes
    Change = Struct.new(:outcome, :name, :code, :test_type, :detail, keyword_init: true)

    OUTCOMES = %i[added unchanged conflict missing].freeze

    attr_reader :changes

    def initialize(source: nil, apply: false)
      @source = source || Catalogue.load
      @apply = apply
      @changes = []
    end

    def apply? = @apply

    def call
      ApplicationRecord.transaction do
        planned = {}

        @source.test_types.each do |row|
          code = row[:apolo_code].to_s.strip.presence
          next if code.nil?

          change = plan(row, code, planned)
          planned[code] = change.test_type if change.outcome == :added
          @changes << change
        end

        write if apply?
      end

      self
    end

    def count(outcome) = changes.count { |change| change.outcome == outcome }

    def summary
      lines = changes.map do |change|
        format("  %-10s %-8s %-14s %s%s", change.outcome, change.code, change.test_type&.national_code || "—",
               change.name, (" — #{change.detail}" if change.detail))
      end

      verb = apply? ? "acrescentados" : "a acrescentar"
      lines << ""
      lines << format("  %d %s, %d já presentes, %d em conflito, %d sem teste",
                      count(:added), verb, count(:unchanged), count(:conflict), count(:missing))
      lines.join("\n")
    end

    private

    def plan(row, code, planned)
      test_type = find_test_type(row)
      change = Change.new(name: row[:name], code: code, test_type: test_type)

      if test_type.nil?
        change.outcome = :missing
        change.detail = "nenhum teste com este id mLab ou este nome"
      elsif test_type.apolo_code == code
        change.outcome = :unchanged
      elsif test_type.apolo_code.present?
        change.outcome = :conflict
        change.detail = "o teste já tem o código Apolo #{test_type.apolo_code}"
      elsif (holder = holder_of(code, test_type, planned))
        change.outcome = :conflict
        change.detail = "o código já é de #{holder.national_code} — #{holder.name}"
      else
        change.outcome = :added
      end

      change
    end

    # The id a seeded test was created from, which survives a rename; the name
    # for a test that was created by hand before the catalogue knew it.
    def find_test_type(row)
      uuid = ExternalMapping.published.own
                            .where(system: CatalogueImporter::SYSTEM, entity_type: TestType.entity_type,
                                   external_code: row[:id].to_s)
                            .pick(:entity_uuid)
      found = uuid && TestType.find_by(uuid: uuid)
      return found if found

      candidates = TestType.where(name: row[:name].to_s.strip).where.not(status: DictionaryEntry::RETIRED).to_a
      candidates.first if candidates.one?
    end

    def holder_of(code, test_type, planned)
      return planned[code] if planned.key?(code) && planned[code] != test_type

      uuid = ExternalMapping.published
                            .where(system: ExternalMapping::APOLO, entity_type: TestType.entity_type,
                                   external_code: code)
                            .where.not(entity_uuid: test_type.uuid)
                            .pick(:entity_uuid)
      uuid && TestType.find_by(uuid: uuid)
    end

    def write
      changes.select { |change| change.outcome == :added }.each do |change|
        change.test_type.apolo_code = change.code
        change.test_type.save!
      end
    end
  end
end
