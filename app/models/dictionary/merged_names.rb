# frozen_string_literal: true

module Dictionary
  # Gives the merged mLab codes of a national node that is already running the
  # names those ids had in mLab, which the catalogue carries in `merged_names`.
  #
  # A laboratory only takes a merged id as the old name of a national entry
  # when the name of its own row under that id confirms it, and a merged id has
  # no row in the catalogue whose name could do that. Dictionary::Seed loads the
  # names on a new node; a node seeded before the catalogue had them must not
  # be seeded again just for these, so this fills them in and nothing else.
  #
  # Only an empty name is filled. A merged code that already has a different
  # name, or that this node does not hold as merged, is reported and left
  # alone. Every entry whose codes gain a name takes one new revision, which is
  # what carries the names to the local nodes and on to their laboratories on
  # their next pull.
  #
  # Re-runnable: a code that already has its name is reported as such and not
  # touched again.
  class MergedNames
    Change = Struct.new(:outcome, :entity_type, :code, :name, :mapping, :detail, keyword_init: true)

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
        @source.merged_names.each do |entity_type, names|
          names.each { |code, name| @changes << plan(entity_type, code, name) }
        end

        write if apply?
      end

      self
    end

    def count(outcome) = changes.count { |change| change.outcome == outcome }

    def summary
      lines = changes.map do |change|
        format("  %-10s %-18s %-6s %s%s", change.outcome, change.entity_type, change.code, change.name,
               (" — #{change.detail}" if change.detail))
      end

      verb = apply? ? "preenchidos" : "a preencher"
      lines << ""
      lines << format("  %d %s, %d já presentes, %d em conflito, %d sem código fundido",
                      count(:added), verb, count(:unchanged), count(:conflict), count(:missing))
      lines.join("\n")
    end

    private

    def plan(entity_type, code, name)
      mapping = ExternalMapping.published.merged
                               .find_by(system: CatalogueImporter::SYSTEM, entity_type: entity_type, external_code: code)
      change = Change.new(entity_type: entity_type, code: code, name: name, mapping: mapping)

      if mapping.nil?
        change.outcome = :missing
        change.detail = "este nó não tem o id fundido"
      elsif mapping.external_name == name
        change.outcome = :unchanged
      elsif mapping.external_name.present?
        change.outcome = :conflict
        change.detail = "o código já tem o nome #{mapping.external_name}"
      else
        change.outcome = :added
      end

      change
    end

    def write
      added = changes.select { |change| change.outcome == :added }

      added.each { |change| change.mapping.update!(external_name: change.name) }

      added.map { |change| [ change.entity_type, change.mapping.entity_uuid ] }.uniq.each do |entity_type, uuid|
        Dictionary.model_for!(entity_type).find_by(uuid: uuid)&.touch_revision!
      end
    end
  end
end
