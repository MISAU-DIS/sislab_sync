# frozen_string_literal: true

require "rails_helper"

RSpec.describe Dictionary::CatalogueImporter do
  let(:source) { CatalogueFixture.load }

  def import(from = source)
    described_class.new(source: from).call
  end

  describe "a first import" do
    it "loads every entity type" do
      import

      expect(Department.count).to eq(2)
      expect(SpecimenType.count).to eq(3)
      expect(Drug.count).to eq(2)
      expect(Organism.count).to eq(2)
      expect(TestType.count).to eq(3)
      expect(TestPanel.count).to eq(2)
    end

    it "leaves everything as a draft, so nothing reaches a local node yet" do
      import

      expect(Dictionary.models.sum { |model| model.published.count }).to eq(0)
      expect(Dictionary.changes_since(0)).to be_empty
    end

    it "allocates national codes rather than carrying the catalogue's keys" do
      import

      expect(TestType.find_by(name: "Hemograma completo").national_code).to match(/\AMOZ-TT-\d{4}\z/)
    end

    it "keeps the catalogue key as an external mapping" do
      import

      test_type = TestType.find_by(name: "Hemograma completo")
      expect(ExternalMapping.resolve(system: "mlab", entity_type: "test_types", external_code: "1"))
        .to eq(test_type.uuid)
    end

    it "records the creation against the import in the publication history" do
      import

      change = DictionaryStatusChange.find_by(entity_uuid: TestType.find_by(name: "Urina II").uuid)
      expect(change.from_status).to be_nil
      expect(change.to_status).to eq("draft")
      expect(change.actor).to eq(described_class::ACTOR)
    end

    it "skips a row with no name instead of inventing one" do
      result = import

      expect(Indicator.count).to eq(4)
      expect(result.skipped).to contain_exactly(
        { entity_type: "indicators", external_code: 4, reason: "sem nome" }
      )
    end
  end

  describe "translation" do
    before { import }

    it "carries the value type of each indicator" do
      expect(Indicator.find_by(name: "Hemoglobina", value_type: "Numeric")).to be_present
      expect(Indicator.find_by(name: "Cultura").value_type).to eq("Free Text")
    end

    it "maps the spelled-out sexes to the letters the rest of the system uses" do
      expect(TestType.find_by(name: "Cultura de sangue").performed_on_sex).to eq("F")
      expect(TestType.find_by(name: "Hemograma completo").performed_on_sex).to eq("Both")
    end

    it "carries the turnaround time and the section" do
      test_type = TestType.find_by(name: "Hemograma completo")

      expect(test_type.target_tat).to eq("4 horas")
      expect(test_type.department.name).to eq("Bioquímica")
    end

    it "carries the LOINC code the catalogue gives an entry" do
      expect(Indicator.find_by(name: "Hemoglobina", value_type: "Numeric").loinc_code).to eq("718-7")
      expect(Indicator.find_by(name: "Cultura").loinc_code).to be_nil
    end

    it "keeps the section code as the ministry code" do
      expect(Department.find_by(name: "Bioquímica").moh_code).to eq("BIO")
    end
  end

  describe "links" do
    before { import }

    it "attaches specimens, indicators and organisms to their tests" do
      test_type = TestType.find_by(name: "Hemograma completo")

      expect(test_type.specimen_types.map(&:name)).to eq([ "Sangue total" ])
      expect(test_type.indicators.map(&:name)).to contain_exactly("Hemoglobina", "Leucócitos")
      expect(TestType.find_by(name: "Cultura de sangue").organisms.map(&:name)).to eq([ "Escherichia coli" ])
    end

    it "attaches drugs to organisms and tests to panels" do
      expect(Organism.find_by(name: "Escherichia coli").drugs.map(&:name)).to eq([ "Amoxicilina" ])
      expect(TestPanel.find_by(name: "Painel básico").test_types.count).to eq(2)
    end

    it "loads the ranges of an indicator" do
      expect(Indicator.find_by(name: "Hemoglobina", value_type: "Numeric").indicator_ranges.count).to eq(3)
    end
  end

  describe "a second import" do
    before { import }

    it "creates nothing and changes nothing" do
      result = import

      expect(result.entities.values.sum { |counts| counts[:created] }).to eq(0)
      expect(result.entities.values.sum { |counts| counts[:updated] }).to eq(0)
      expect(Dictionary.models.sum(&:count)).to eq(21)
    end

    # The cursor is what every local node walks. An import that moved it without
    # anything having changed would have every node in the country re-download
    # the dictionary for nothing.
    it "does not move the revision cursor" do
      expect { import }.not_to change(Dictionary, :cursor)
    end

    it "does not pile up duplicate links or ranges" do
      before_counts = [ TestTypeIndicator.count, IndicatorRange.count, OrganismDrug.count,
                        TestTypeSpecimenType.count, TestPanelTestType.count ]

      import

      expect([ TestTypeIndicator.count, IndicatorRange.count, OrganismDrug.count,
               TestTypeSpecimenType.count, TestPanelTestType.count ]).to eq(before_counts)
    end

    it "does not add to the publication history" do
      expect { import }.not_to change(DictionaryStatusChange, :count)
    end
  end

  describe "when a newer catalogue is loaded" do
    before { import }

    it "updates an entry the catalogue renamed" do
      import(source.change(:test_types, 1, name: "Hemograma"))

      expect(TestType.find_by(name: "Hemograma")).to be_present
      expect(TestType.count).to eq(3)
    end

    it "moves the cursor only for what actually changed" do
      cursor = Dictionary.cursor

      import(source.change(:test_types, 1, name: "Hemograma"))

      expect(Dictionary.changes_since(cursor)).to be_empty # still a draft
      expect(TestType.find_by(name: "Hemograma").revision).to be > cursor
    end

    it "removes a link the catalogue dropped" do
      import(source.replace(:test_type_indicator_links, [ { test_type_id: 1, indicator_id: 1 } ]))

      expect(TestType.find_by(name: "Hemograma completo").indicators.map(&:name)).to eq([ "Hemoglobina" ])
    end

    it "moves a test type whose links changed, so the delta carries them" do
      test_type = TestType.find_by(name: "Hemograma completo")
      test_type.activate!(actor: "spec")
      cursor = Dictionary.cursor

      import(source.replace(:test_type_indicator_links, [ { test_type_id: 1, indicator_id: 1 } ]))

      expect(Dictionary.changes_since(cursor).map(&:last)).to include(test_type.reload)
    end

    # It cannot simply be deleted: a local node may already hold it, and only a
    # retirement travels down the delta.
    it "retires an entry the catalogue no longer carries" do
      result = import(source.without(:test_types, 2))

      entry = TestType.find_by(name: "Urina II")
      expect(entry).to be_retired
      expect(entry.deleted_at).to be_present
      expect(result.retired["test_types"]).to eq(1)
    end

    it "records the retirement with a reason" do
      import(source.without(:test_types, 2))

      change = DictionaryStatusChange.for_entity(TestType.find_by(name: "Urina II").uuid).last
      expect(change.to_status).to eq("retired")
      expect(change.reason).to include("já não existe")
    end

    it "leaves an entry retired without churning it on later runs" do
      import(source.without(:test_types, 2))
      revision = TestType.find_by(name: "Urina II").revision

      import(source.without(:test_types, 2))

      expect(TestType.find_by(name: "Urina II").revision).to eq(revision)
    end
  end

  describe "ids the catalogue merged into another row" do
    def mapped(code)
      ExternalMapping.published.find_by(system: "mlab", entity_type: "indicators", external_code: code)
    end

    def entry(code)
      Indicator.find_by(uuid: mapped(code).entity_uuid)
    end

    it "translates a merged id to the entry of the row that replaced it" do
      import

      expect(mapped("9")).to be_merged
      expect(mapped("9").entity_uuid).to eq(mapped("1").entity_uuid)
    end

    it "does not count a merged id as a row the catalogue has dropped" do
      import
      Dictionary::Promotion.new(actor: "spec").call

      expect { import }.not_to(change { entry("1").status })
    end

    it "moves the entry that gains an id, so the feed carries it" do
      import
      Dictionary::Promotion.new(actor: "spec").call
      cursor = Dictionary.cursor

      import(source.replace(:merged_ids, { indicators: { "9": 1, "8": 2 }, rejection_reasons: { "9": 1 } }))

      expect(Dictionary.changes_since(cursor).map { |(_, record)| record.uuid }).to eq([ mapped("2").entity_uuid ])
    end

    it "retires the entry of a row a newer catalogue merges into another" do
      import
      Dictionary::Promotion.new(actor: "spec").call
      leucocytes = entry("2")

      import(source.without(:indicators, 2).replace(:merged_ids, { indicators: { "9": 1, "2": 1 } }))

      expect(leucocytes.reload).to be_retired
      expect(mapped("2")).to be_merged
      expect(mapped("2").entity_uuid).to eq(mapped("1").entity_uuid)
      expect(DictionaryStatusChange.where(entity_uuid: leucocytes.uuid).last.reason)
        .to eq("fundido em #{entry('1').national_code}")
    end

    # The row is back, so the id names a measurement of its own again. Reading
    # the merged mapping as its identity would rename the entry it had been
    # merged into.
    it "gives a row that returns under a merged id an entry of its own" do
      import
      hemoglobin = entry("1")

      import(source.replace(:merged_ids, {})
                   .replace(:indicators, source.indicators + [ { id: 9, name: "Hemoglobina (g/L)", unit: "g/L",
                                                                 value_type: "Numeric" } ]))

      expect(mapped("9")).not_to be_merged
      expect(entry("9").name).to eq("Hemoglobina (g/L)")
      expect(hemoglobin.reload.name).to eq("Hemoglobina")
    end

    it "keeps the name a merged id had in mLab" do
      import

      expect(mapped("9").external_name).to eq("HGB")
    end

    it "names a merged id a catalogue without names left unnamed, and moves its entry" do
      import(source.replace(:merged_names, {}))
      Dictionary::Promotion.new(actor: "spec").call
      cursor = Dictionary.cursor

      import

      expect(mapped("9").external_name).to eq("HGB")
      expect(Dictionary.changes_since(cursor).map { |(_, record)| record.uuid }).to eq([ mapped("1").entity_uuid ])
    end

    it "keeps the name of a merged id when the catalogue gives none" do
      import

      import(source.replace(:merged_names, {}))

      expect(mapped("9").external_name).to eq("HGB")
    end

    it "keeps the name of an id when a newer catalogue merges its row into another" do
      import

      import(source.without(:indicators, 2).replace(:merged_ids, { indicators: { "9": 1, "2": 1 } }))

      expect(mapped("2").external_name).to eq("Leucócitos")
    end

    it "forgets a merged id the catalogue no longer lists" do
      import

      import(source.replace(:merged_ids, {}))

      expect(mapped("9")).to be_nil
    end

    it "skips an id merged into a row the catalogue does not have" do
      result = import(source.replace(:merged_ids, { indicators: { "9": 77 } }))

      expect(mapped("9")).to be_nil
      expect(result.skipped).to include(
        { entity_type: "indicators", external_code: "9", reason: "fundido em 77, que não existe" }
      )
    end
  end

  describe "the reasons a sample is refused" do
    def reason(name) = RejectionReason.find_by(name: name)

    def code_of(record)
      ExternalMapping.published.find_by(system: "hl7_0490", entity_uuid: record.uuid)&.external_code
    end

    it "loads them with the laboratory system's id, like any other entry" do
      import

      expect(ExternalMapping.resolve(system: "mlab", entity_type: "rejection_reasons", external_code: "2"))
        .to eq(reason("Amostra coagulada").uuid)
      expect(ExternalMapping.resolve(system: "mlab", entity_type: "rejection_reasons", external_code: "9"))
        .to eq(reason("Amostra hemolisada").uuid)
    end

    # LOINC names the question and leaves the answers to HL7's table 0490.
    it "carries the HL7 reject-reason code of a reason that has one" do
      import

      expect(code_of(reason("Amostra hemolisada"))).to eq("RH")
      expect(code_of(reason("Amostra coagulada"))).to be_nil
    end

    it "publishes the code with the entry" do
      import

      expect(Dictionary::Serializer.call("rejection_reasons", reason("Amostra hemolisada"))[:external_codes])
        .to include({ system: "hl7_0490", code: "RH", merged: false })
    end

    it "moves the entry when its code changes, and not when it does not" do
      import
      Dictionary::Promotion.new(actor: "spec").call
      cursor = Dictionary.cursor

      import
      expect(Dictionary.cursor).to eq(cursor)

      import(source.change(:rejection_reasons, 2, hl7_code: "RC"))
      expect(Dictionary.changes_since(cursor).map { |(_, record)| record.name }).to eq([ "Amostra coagulada" ])
    end

    # A node seeded by an earlier release holds reasons no catalogue key points
    # at. Loading this catalogue must find them, not stand a second set beside.
    it "takes over a reason that was there before, by its name or the one it used to have" do
      same = create(:rejection_reason, name: "Amostra hemolisada")
      renamed = create(:rejection_reason, name: "Cadeia de frio quebrada")

      import

      expect(RejectionReason.count).to eq(3)
      expect(same.reload.name).to eq("Amostra hemolisada")
      expect(renamed.reload.name).to eq("Transporte ou conservação inadequados")
      expect(code_of(renamed)).to eq("RR")
    end
  end

  describe "rows that exist only on the national node" do
    # The fixture creates four indicators (one row has no name), so the next
    # code the sequence hands out is MOZ-TI-0005.
    def with_national_only(code)
      row = { id: code, national_only: true, name: "IG#", unit: "10^3/uL", description: nil, value_type: "Numeric" }

      source.replace(:indicators, source.indicators + [ row ])
            .replace(:test_type_indicator_links,
                     source.test_type_indicator_links + [ { test_type_id: 1, indicator_id: code } ])
    end

    it "gives the entry the national code its key names, linked where the catalogue says" do
      import(with_national_only("MOZ-TI-0005"))

      indicator = Indicator.find_by(national_code: "MOZ-TI-0005")
      expect(indicator).to have_attributes(name: "IG#", unit: "10^3/uL", value_type: "Numeric")
      expect(TestType.find_by(name: "Hemograma completo").indicators).to include(indicator)
    end

    it "files no mLab code for it" do
      import(with_national_only("MOZ-TI-0005"))

      uuid = Indicator.find_by(national_code: "MOZ-TI-0005").uuid
      expect(ExternalMapping.where(entity_uuid: uuid)).to be_empty
    end

    it "finds it again by its national code on a second run" do
      import(with_national_only("MOZ-TI-0005"))

      expect { import(with_national_only("MOZ-TI-0005")) }.not_to change(Indicator, :count)
      expect(TestType.find_by(name: "Hemograma completo").indicators.where(national_code: "MOZ-TI-0005").count).to eq(1)
    end

    it "refuses the whole catalogue when the sequence would give it another code" do
      expect { import(with_national_only("MOZ-TI-0009")) }
        .to raise_error(described_class::NationalCodeMismatch, /MOZ-TI-0009.*MOZ-TI-0005/)
      expect(Indicator.count).to eq(0)
    end
  end

  describe "the Apolo codes of the tests" do
    def test_type(name) = TestType.find_by(name: name)

    it "keeps each one as a published external code, beside the national code" do
      import

      expect(test_type("Hemograma completo").apolo_code).to eq("1")
      expect(test_type("Hemograma completo").national_code).to match(/\AMOZ-TT-\d{4}\z/)
      expect(test_type("Cultura de sangue").apolo_code).to be_nil
      expect(Dictionary::Serializer.call("test_types", test_type("Urina II"))[:external_codes])
        .to include({ system: "apolo", code: "400", merged: false })
    end

    it "moves the test when its code changes, and not when it does not" do
      import
      Dictionary::Promotion.new(actor: "spec").call
      cursor = Dictionary.cursor

      import
      expect(Dictionary.cursor).to eq(cursor)

      import(source.change(:test_types, 2, apolo_code: 401))
      expect(Dictionary.changes_since(cursor).map { |(_, record)| record.name }).to eq([ "Urina II" ])
      expect(test_type("Urina II").apolo_code).to eq("401")
    end

    it "leaves a code given by hand to a test the catalogue has none for" do
      import
      culture = test_type("Cultura de sangue")
      culture.update!(apolo_code: "247")

      import

      expect(culture.reload.apolo_code).to eq("247")
    end
  end
end
