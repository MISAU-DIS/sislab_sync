# frozen_string_literal: true

module Dictionary
  # Loads a catalogue into the national dictionary.
  #
  # Re-runnable. Identity comes from ExternalMapping: each row's key in the
  # catalogue is kept as the external code, so a second run finds what the
  # first run created and updates it instead of making a second copy. An entry
  # a newer catalogue no longer carries is retired, rather than left behind as
  # a national fact that nobody maintains.
  #
  # An id the catalogue merged into another row is kept as a mapping too, marked
  # `merged`: it translates to the entry of the row that replaced it, and is
  # never taken for an entry's identity. It keeps the name the id had in mLab,
  # where the catalogue gives one.
  #
  # A row marked `national_only` (see Dictionary::Catalogue) is not an mLab row:
  # no mapping is written for it. It is found again by the national code its
  # key names, and when it is created the code the sequence hands out has to be
  # that one, or the import is rolled back. Because it has no mapping, dropping
  # it from a newer catalogue does not retire it.
  #
  # Everything arrives as a draft. Nothing reaches a local node until somebody
  # promotes it — see Dictionary::Promotion.
  class CatalogueImporter
    class NationalCodeMismatch < StandardError; end

    # The catalogue's row keys are the ids the rows had in mLab, so the mapping
    # is filed under that system: it is also how a laboratory's mLab codes are
    # translated to national ones.
    SYSTEM = "mlab"
    ACTOR = "catálogo nacional"

    # The catalogue writes the words out; we store the single letters the rest
    # of the system uses.
    SEXES = { "Both" => "Both", "Male" => "M", "Female" => "F" }.freeze

    attr_reader :entities, :links, :retired, :skipped

    def initialize(source:)
      @source = source
      @entities = {}
      @links = Hash.new(0)
      @retired = Hash.new(0)
      @skipped = []
      @uuid_of = {}
      @id_of = {}
      @seen = Hash.new { |hash, key| hash[key] = Set.new }
      @national_only = Hash.new { |hash, key| hash[key] = Set.new }
    end

    # One transaction: a half-imported dictionary is worse than none, and the
    # revision sequence is held throughout, so no other writer can interleave.
    def call
      ApplicationRecord.transaction do
        import_departments
        import_specimen_types
        import_drugs
        import_organisms
        import_indicators
        import_test_types
        import_test_panels
        import_rejection_reasons
        import_merged_ids
        retire_entries_absent_from_source
      end

      self
    end

    def summary
      lines = entities.map do |entity_type, counts|
        format("  %-16s %4d criados  %4d actualizados  %4d sem alteração  %3d retirados",
               entity_type, counts[:created], counts[:updated], counts[:unchanged], retired[entity_type].to_i)
      end

      lines += links.sort.map { |label, count| format("  %-16s %4d", label, count) }
      lines << format("  %-16s %4d", "ignorados", skipped.length) if skipped.any?
      lines.join("\n")
    end

    private

    # ---------- entities ----------

    def import_departments
      @source.departments.each do |row|
        upsert(Department, "departments", row, name: clean(row[:name]), moh_code: row[:code].presence)
      end
    end

    def import_specimen_types
      @source.specimen_types.each do |row|
        upsert(SpecimenType, "specimen_types", row,
               name: clean(row[:name]), description: clean(row[:description]))
      end
    end

    def import_drugs
      @source.drugs.each do |row|
        upsert(Drug, "drugs", row,
               name: clean(row[:name]), short_name: clean(row[:short_name]),
               loinc_code: clean(row[:loinc_code]))
      end
    end

    def import_organisms
      @source.organisms.each do |row|
        upsert(Organism, "organisms", row, name: clean(row[:name]), description: clean(row[:description]))
      end

      reconcile_links(
        join_model: OrganismDrug,
        owner_column: :organism_id,
        target_column: :drug_id,
        label: "organismo/fármaco",
        desired: desired_links(@source.organism_drug_links, "organisms", :organism_id, "drugs", :drug_id)
      )
    end

    def import_indicators
      @source.indicators.each do |row|
        next if skip(row, "indicators", "sem nome")

        upsert(Indicator, "indicators", row,
               name: clean(row[:name]),
               unit: clean(row[:unit]),
               description: clean(row[:description]),
               value_type: row[:value_type],
               loinc_code: clean(row[:loinc_code]))
      end

      import_indicator_ranges
    end

    def import_indicator_ranges
      by_indicator = @source.indicator_ranges.group_by { |row| row[:test_indicator_id].to_s }

      keys("indicators").each do |key|
        indicator_id = @id_of[[ "indicators", key ]]
        next unless indicator_id

        desired = (by_indicator[key] || []).map { |row| range_attributes(row) }
        replace_ranges(indicator_id, desired)
      end
    end

    def range_attributes(row)
      {
        age_min: row[:min_age],
        age_max: row[:max_age],
        sex: SEXES.fetch(row[:sex].to_s, "Both"),
        range_lower: row[:lower_range],
        range_upper: row[:upper_range],
        interpretation: clean(row[:interpretation]),
        value: clean(row[:value])
      }
    end

    # Ranges have no identity of their own worth preserving, so the set
    # is compared as a whole and only rewritten when it actually differs. That
    # keeps a re-run from bumping every indicator's revision.
    def replace_ranges(indicator_id, desired)
      existing = IndicatorRange.where(indicator_id: indicator_id).map { |range| range_attributes_of(range) }
      return if existing.map { |attributes| range_key(attributes) }.sort ==
                desired.map { |attributes| range_key(attributes) }.sort

      IndicatorRange.where(indicator_id: indicator_id).destroy_all
      desired.each do |attributes|
        IndicatorRange.create!(attributes.merge(indicator_id: indicator_id))
        @links["intervalos"] += 1
      end
    end

    # A comparable, engine-independent shape for one range. Decimals are pinned
    # to four places because the catalogue and the column do not write them the
    # same way, and comparing the raw values would rewrite every range on every
    # run.
    def range_key(attributes)
      [
        attributes[:age_min].to_s,
        attributes[:age_max].to_s,
        attributes[:sex].to_s,
        decimal_key(attributes[:range_lower]),
        decimal_key(attributes[:range_upper]),
        attributes[:interpretation].to_s,
        attributes[:value].to_s
      ]
    end

    def decimal_key(value)
      return "" if value.nil?

      BigDecimal(value.to_s).round(4).to_s("F")
    end

    def range_attributes_of(range)
      {
        age_min: range.age_min,
        age_max: range.age_max,
        sex: range.sex,
        range_lower: range.range_lower,
        range_upper: range.range_upper,
        interpretation: range.interpretation,
        value: range.value
      }
    end

    def import_test_types
      @source.test_types.each do |row|
        department_id = @id_of[[ "departments", row[:department_id].to_s ]]

        record = upsert(TestType, "test_types", row,
                        name: clean(row[:name]),
                        short_name: clean(row[:short_name]),
                        department_id: department_id,
                        target_tat: clean(row[:target_tat]),
                        performed_on_sex: SEXES.fetch(row[:sex].to_s, "Both"),
                        loinc_code: clean(row[:loinc_code]))

        apolo_code!(record, clean(row[:apolo_code]))
      end

      reconcile_links(
        join_model: TestTypeSpecimenType,
        owner_column: :test_type_id,
        target_column: :specimen_type_id,
        label: "teste/espécime",
        desired: desired_links(@source.test_type_specimen_links, "test_types", :test_type_id,
                               "specimen_types", :specimen_type_id)
      )

      reconcile_links(
        join_model: TestTypeIndicator,
        owner_column: :test_type_id,
        target_column: :indicator_id,
        label: "teste/indicador",
        desired: desired_links(@source.test_type_indicator_links, "test_types", :test_type_id,
                               "indicators", :indicator_id)
      )

      reconcile_links(
        join_model: TestTypeOrganism,
        owner_column: :test_type_id,
        target_column: :organism_id,
        label: "teste/organismo",
        desired: desired_links(@source.test_type_organism_links, "test_types", :test_type_id,
                               "organisms", :organism_id)
      )
    end

    def import_test_panels
      @source.test_panels.each do |row|
        upsert(TestPanel, "test_panels", row,
               name: clean(row[:name]), short_name: clean(row[:short_name]),
               description: clean(row[:description]))
      end

      reconcile_links(
        join_model: TestPanelTestType,
        owner_column: :test_panel_id,
        target_column: :test_type_id,
        label: "painel/teste",
        desired: desired_links(@source.test_panel_test_type_links, "test_panels", :test_panel_id,
                               "test_types", :test_type_id)
      )
    end

    def import_rejection_reasons
      @source.rejection_reasons.each do |row|
        adopt_by_name(RejectionReason, "rejection_reasons", row)
        record = upsert(RejectionReason, "rejection_reasons", row, name: clean(row[:name]))
        standard_code!(record, ExternalMapping::HL7_REJECT_REASON, clean(row[:hl7_code]))
      end
    end

    # A reason that existed before the catalogue carried reasons has no key to
    # be found by. It is the same reason if it goes by the row's name, or by a
    # name the row says it used to have, and taking it over is what keeps a
    # node from ending up with two entries for one reason.
    def adopt_by_name(model, entity_type, row)
      code = row[:id].to_s
      return if mappings(entity_type).own.exists?(external_code: code)

      names = [ row[:name], *row[:formerly] ].filter_map { |name| clean(name) }
      claimed = mappings(entity_type).own.select(:entity_uuid)
      record = model.where(name: names).where.not(uuid: claimed).order(:id).first
      return if record.nil?

      own_mapping!(entity_type, code, record, row[:name])
    end

    # The code a standard gives this entry, published with it like the codes of
    # the laboratory systems. One entry per code: a table that says "hemolysis"
    # once cannot point at two reasons.
    def standard_code!(record, system, code)
      scope = ExternalMapping.published.where(system: system, entity_type: record.class.entity_type)
      held = scope.where(entity_uuid: record.uuid)
      return if held.pluck(:external_code) == [ code ].compact

      held.destroy_all

      if code
        mapping = scope.find_or_initialize_by(external_code: code)
        republish(record.class.entity_type, mapping.entity_uuid) if mapping.persisted?
        mapping.update!(entity_uuid: record.uuid, merged: false)
      end

      record.touch_revision!
    end

    # A test's Apolo code, where the catalogue knows it. A row without one says
    # nothing about Apolo, so a code given to the test by hand on the national
    # node is left where it is.
    def apolo_code!(record, code)
      return if code.nil?

      standard_code!(record, ExternalMapping::APOLO, code)
    end

    # ---------- machinery ----------

    def upsert(model, entity_type, row, attributes)
      return upsert_national_only(model, entity_type, row, attributes) if row[:national_only]

      external_code = row[:id].to_s
      @seen[entity_type] << external_code

      record = existing_record(model, entity_type, external_code)

      if record
        update_record(record, entity_type, attributes)
      else
        record = create_record(model, entity_type, attributes)
        own_mapping!(entity_type, external_code, record, row[:name])
      end

      remember(entity_type, external_code, record)
    end

    # The row's key is the national code the entry has on the national node.
    # The sequence numbers entries in the order they are created, so a fresh
    # node reaches the same code only if the row sits where the entry was
    # created there; a catalogue that moves it fails here rather than shipping
    # a code the country already gave to something else.
    def upsert_national_only(model, entity_type, row, attributes)
      national_code = row[:id].to_s
      @national_only[entity_type] << national_code

      record = model.find_by(national_code: national_code)

      if record
        update_record(record, entity_type, attributes)
      else
        record = create_record(model, entity_type, attributes)

        unless record.national_code == national_code
          raise NationalCodeMismatch,
                "#{entity_type} #{row[:name].inspect} was meant to be #{national_code}, " \
                "but the sequence gave it #{record.national_code}"
        end
      end

      remember(entity_type, national_code, record)
    end

    def update_record(record, entity_type, attributes)
      record.assign_attributes(attributes)

      if record.changed?
        record.save!
        bump(entity_type, :updated)
      else
        bump(entity_type, :unchanged)
      end
    end

    def create_record(model, entity_type, attributes)
      record = model.create!(attributes.merge(status: DictionaryEntry::DRAFT, status_actor: ACTOR))
      bump(entity_type, :created)
      record
    end

    def remember(entity_type, key, record)
      @uuid_of[[ entity_type, key ]] = record.uuid
      @id_of[[ entity_type, key ]] = record.id
      record
    end

    # Every key this run imported for the entity: mLab ids and national codes.
    def keys(entity_type)
      @seen[entity_type] | @national_only[entity_type]
    end

    # Only a code an entry was created from identifies it. A merged code points
    # at another row's entry, and a row that returns to the catalogue under that
    # code is a new entry, not a new name for the one it had been merged into.
    def existing_record(model, entity_type, external_code)
      uuid = mappings(entity_type).own.where(external_code: external_code).pick(:entity_uuid)
      uuid && model.find_by(uuid: uuid)
    end

    def own_mapping!(entity_type, external_code, record, name)
      mapping = mappings(entity_type).find_or_initialize_by(external_code: external_code)
      previous = mapping.entity_uuid if mapping.persisted?

      mapping.update!(entity_uuid: record.uuid, merged: false, external_name: name)
      republish(entity_type, previous)
    end

    def mappings(entity_type)
      ExternalMapping.published.where(system: SYSTEM, entity_type: entity_type)
    end

    # ---------- merged ids ----------

    # The codes travel inside the entry they translate to, so an entry that
    # gains or loses one has to move for the laboratories to hear of it.
    def import_merged_ids
      merged_ids = @source.merged_ids
      merged_names = @source.merged_names

      Dictionary::ENTITIES.each_key do |entity_type|
        pairs = merged_ids.fetch(entity_type, {})
        names = merged_names.fetch(entity_type, {})

        pairs.each do |merged_code, kept_code|
          uuid = @uuid_of[[ entity_type, kept_code ]]

          if uuid.nil?
            @skipped << { entity_type: entity_type, external_code: merged_code,
                          reason: "fundido em #{kept_code}, que não existe" }
            next
          end

          merge_mapping(entity_type, merged_code, uuid, names[merged_code])
        end

        forget_merged_ids(entity_type, pairs.keys)
      end
    end

    # A catalogue that gives no name for the id says nothing about it, so a
    # name already held is kept.
    def merge_mapping(entity_type, merged_code, uuid, name)
      mapping = mappings(entity_type).find_or_initialize_by(external_code: merged_code)

      if mapping.persisted? && mapping.merged? && mapping.entity_uuid == uuid
        rename_merged_mapping(entity_type, mapping, name)
        return
      end

      previous = mapping.entity_uuid if mapping.persisted?
      had_entry_of_its_own = mapping.persisted? && !mapping.merged?
      mapping.update!(entity_uuid: uuid, merged: true, external_name: name || mapping.external_name)

      if had_entry_of_its_own
        retire_merged_entry(entity_type, previous, into: uuid)
      else
        republish(entity_type, previous)
      end

      republish(entity_type, uuid)
      @links["ids fundidos"] += 1
    end

    # The name travels with the code, inside the entry it translates to.
    def rename_merged_mapping(entity_type, mapping, name)
      return if name.nil? || mapping.external_name == name

      mapping.update!(external_name: name)
      republish(entity_type, mapping.entity_uuid)
      @links["ids fundidos (nome)"] += 1
    end

    # The entry an earlier catalogue created for a row this one merged into
    # another. Its code now translates to the surviving entry, so nothing else
    # would ever find it to retire it.
    def retire_merged_entry(entity_type, uuid, into:)
      model = Dictionary.model_for!(entity_type)
      entry = model.find_by(uuid: uuid)
      return if entry.nil? || entry.retired? || uuid == into

      kept = model.find_by(uuid: into)
      entry.retire!(actor: ACTOR, reason: "fundido em #{kept&.national_code}")
      @retired[entity_type] += 1
    end

    # A code this catalogue no longer lists as merged, and has not given a row
    # of its own either, translates to nothing.
    def forget_merged_ids(entity_type, listed)
      mappings(entity_type).merged.where.not(external_code: listed).find_each do |mapping|
        mapping.destroy!
        republish(entity_type, mapping.entity_uuid)
        @links["ids fundidos (removidos)"] += 1
      end
    end

    def republish(entity_type, uuid)
      return if uuid.blank?

      Dictionary.model_for!(entity_type).find_by(uuid: uuid)&.touch_revision!
    end

    # Translates a list of catalogue key pairs into our own ids. Owners with no
    # links are included with an empty list, so a link the catalogue dropped is
    # removed here.
    def desired_links(rows, owner_entity, owner_key, target_entity, target_key)
      desired = keys(owner_entity).each_with_object({}) do |key, hash|
        id = @id_of[[ owner_entity, key ]]
        hash[id] = [] if id
      end

      rows.each do |row|
        owner_id = @id_of[[ owner_entity, row[owner_key].to_s ]]
        target_id = @id_of[[ target_entity, row[target_key].to_s ]]
        next unless owner_id && target_id

        desired[owner_id] ||= []
        desired[owner_id] << target_id
      end

      desired.transform_values(&:uniq)
    end

    def reconcile_links(join_model:, owner_column:, target_column:, desired:, label:)
      desired.each do |owner_id, target_ids|
        existing = join_model.where(owner_column => owner_id).pluck(target_column)

        (target_ids - existing).each do |target_id|
          join_model.create!(owner_column => owner_id, target_column => target_id)
          @links[label] += 1
        end

        stale = existing - target_ids
        next if stale.empty?

        join_model.where(owner_column => owner_id, target_column => stale).destroy_all
        @links["#{label} (removidos)"] += stale.length
      end
    end

    # An entry an earlier catalogue created and this one no longer carries. It
    # cannot simply be deleted: a local node may already hold it, and only a retirement
    # travels down the delta.
    def retire_entries_absent_from_source
      Dictionary::ENTITIES.each_key do |entity_type|
        model = Dictionary.model_for!(entity_type)

        mappings(entity_type).own.where.not(external_code: @seen[entity_type].to_a).find_each do |mapping|
          entry = model.find_by(uuid: mapping.entity_uuid)
          next if entry.nil? || entry.retired?

          entry.retire!(actor: ACTOR, reason: "já não existe no catálogo")
          @retired[entity_type] += 1
        end
      end
    end

    def skip(row, entity_type, reason)
      return false if clean(row[:name]).present?

      @skipped << { entity_type: entity_type, external_code: row[:id], reason: reason }
      true
    end

    def bump(entity_type, key)
      @entities[entity_type] ||= { created: 0, updated: 0, unchanged: 0 }
      @entities[entity_type][key] += 1
    end

    def clean(value)
      value.to_s.strip.presence
    end
  end
end
