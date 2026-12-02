# frozen_string_literal: true

module Dictionary
  # Finding dictionary entries by what a person types, and saying why each one
  # was found.
  #
  # A name matches from its start. A code matches only whole: the national
  # code, the MISAU code, the LOINC code, or any code a client system publishes
  # for the entry — an Apolo code, an mLab id. The same number can be the Apolo
  # code of one test and the mLab id of another, so every entry it names is
  # found, each with the code that found it, and the person choosing between
  # them can see which system each number came from.
  class SearchMatch
    # `kind` is `name`, a column (`national_code`, `moh_code`, `loinc_code`) or
    # `external`, in which case `system` and `merged` say whose code it is.
    Reason = Struct.new(:kind, :code, :system, :merged, keyword_init: true)

    COLUMNS = %i[national_code moh_code loinc_code].freeze

    def initialize(model, term)
      @model = model
      @term = term.to_s.strip
    end

    def blank? = @term.blank?

    def apply(relation)
      return relation if blank?

      like = "#{ActiveRecord::Base.sanitize_sql_like(@term)}%"
      by_column = relation.where("name LIKE :like OR national_code = :exact OR moh_code = :exact OR " \
                                 "loinc_code = :exact", like: like, exact: @term.upcase)

      by_column.or(relation.where(uuid: external_codes.select(:entity_uuid)))
    end

    # { entry id => [Reason, ...] }, most specific first: a code before the
    # name, because a code names one entry and a name prefix names many.
    def reasons_for(entries)
      return {} if blank?

      external = external_codes.where(entity_uuid: entries.map(&:uuid)).group_by(&:entity_uuid)

      entries.to_h do |entry|
        reasons = COLUMNS.filter_map do |column|
          value = entry.public_send(column)
          Reason.new(kind: column.to_s, code: value) if value.present? && value.casecmp?(@term)
        end

        reasons += Array(external[entry.uuid]).map do |mapping|
          Reason.new(kind: "external", code: mapping.external_code, system: mapping.system, merged: mapping.merged)
        end

        # The database compares names without regard to accents, which Ruby
        # does not, so an entry found by nothing else was found by its name.
        reasons << Reason.new(kind: "name", code: entry.name) if reasons.empty? || name_matches?(entry.name)

        [ entry.id, reasons ]
      end
    end

    private

    # Published codes only. A code registered for a single client is that
    # client's business and is not something to find an entry by on screen.
    def external_codes
      ExternalMapping.published
                     .where(entity_type: @model.entity_type, external_code: @term)
                     .order(:system, :merged, :external_code)
    end

    def name_matches?(name)
      name.to_s.downcase.start_with?(@term.downcase)
    end
  end
end
