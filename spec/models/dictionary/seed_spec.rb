# frozen_string_literal: true

require "rails_helper"

RSpec.describe Dictionary::Seed do
  def seed(**options)
    described_class.new(source: CatalogueFixture.load, actor: "spec", **options).call
  end

  describe "standing a national node up" do
    it "publishes the whole catalogue, because a draft reaches no laboratory" do
      seed

      expect(TestType.active.count).to eq(3)
      expect(Dictionary.models.sum { |model| model.drafts.count }).to eq(0)
    end

    it "publishes the reasons a sample is refused, which the catalogue carries like everything else" do
      seed

      expect(RejectionReason.active.pluck(:name)).to contain_exactly(
        "Amostra hemolisada", "Amostra coagulada", "Transporte ou conservação inadequados"
      )
    end

    it "records who published each entry, the way any other promotion does" do
      seed

      change = DictionaryStatusChange.find_by(entity_uuid: TestType.find_by(name: "Urina II").uuid,
                                              to_status: DictionaryEntry::ACTIVE)
      expect(change.actor).to eq("spec")
    end

    it "holds back a test a laboratory could not use, when asked to" do
      result = seed(skip_blocked: true)

      # The fixture carries the two shapes a laboratory cannot work with: one
      # test with no indicators and one with no specimen type.
      expect(TestType.find_by(name: "Cultura de sangue")).to be_draft
      expect(result.promotion.held_back["test_types"]).to eq(2)
    end
  end

  describe "running it again" do
    it "changes nothing the first run did" do
      seed
      revisions = TestType.order(:id).pluck(:revision)

      result = seed

      expect(TestType.count).to eq(3)
      expect(TestType.order(:id).pluck(:revision)).to eq(revisions)
      expect(result.promotion.summary).to eq("  nada para promover")
      expect(RejectionReason.count).to eq(3)
    end
  end

  describe "the catalogue shipped with the release" do
    it "stands a node up with the whole of it published" do
      result = described_class.new(actor: "spec").call
      catalogue = Dictionary::Catalogue.load

      expect(TestType.active.count).to eq(catalogue.test_types.length)
      expect(TestPanel.active.count).to eq(catalogue.test_panels.length)
      expect(Dictionary.models.sum { |model| model.drafts.count }).to eq(0)
      expect(result.published).to eq(Dictionary.models.sum { |model| model.active.count })
    end

    # Created by hand on the national node after the mLab rows, and carried by
    # the catalogue so that a node seeded afresh gives them the same codes.
    it "gives the indicators created on the national node their codes there, on the Hemograma Completo" do
      described_class.new(actor: "spec").call

      expected = {
        "MOZ-TI-0261" => [ "IG#", "10^3/uL" ], "MOZ-TI-0262" => [ "IG%", "%" ],
        "MOZ-TI-0263" => [ "RET-He", "pg" ], "MOZ-TI-0264" => [ "IRF", "%" ],
        "MOZ-TI-0265" => [ "LFR", "%" ], "MOZ-TI-0266" => [ "MFR", "%" ], "MOZ-TI-0267" => [ "HFR", "%" ]
      }
      indicators = Indicator.where(national_code: expected.keys)

      expect(indicators.to_h { |row| [ row.national_code, [ row.name, row.unit ] ] }).to eq(expected)
      expect(indicators.map(&:value_type).uniq).to eq([ "Numeric" ])
      expect(indicators).to all(be_active)
      expect(TestType.find_by(national_code: "MOZ-TT-0035").indicators).to include(*indicators)
      expect(ExternalMapping.where(entity_uuid: indicators.map(&:uuid))).to be_empty
      expect(Indicator.find_by(national_code: "MOZ-TI-0213")).to have_attributes(name: "RET %")
    end

    # Every test of the HCM requisition form with a one-to-one match in the
    # catalogue. "Tempo de Sangramento" is on the form and not in the catalogue.
    it "gives the tests Apolo knows their Apolo code, beside the national code" do
      described_class.new(actor: "spec").call

      apolo = ExternalMapping.published.where(system: "apolo", entity_type: "test_types")
      expect(apolo.count).to eq(114)
      expect(apolo.distinct.count(:entity_uuid)).to eq(114)
      expect(TestType.find_by(name: "Hepatite A").apolo_code).to eq("70")
      expect(TestType.find_by(name: "Hepatite A").national_code).to match(/\AMOZ-TT-\d{4}\z/)
    end
  end
end
