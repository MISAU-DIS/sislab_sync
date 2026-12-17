# frozen_string_literal: true

require "rails_helper"

RSpec.describe TestType do
  describe "the Apolo code" do
    def apolo_mappings = ExternalMapping.published.where(system: "apolo")

    it "is published as an external code, and the national code stays what it was" do
      test_type = create(:test_type)
      national_code = test_type.national_code

      test_type.update!(apolo_code: "70")

      expect(test_type.reload.apolo_code).to eq("70")
      expect(test_type.national_code).to eq(national_code)
      expect(Dictionary::Serializer.call("test_types", test_type)[:external_codes])
        .to eq([ { system: "apolo", code: "70", merged: false } ])
    end

    it "can be given when the test is created" do
      test_type = described_class.create!(name: "Hepatite A", performed_on_sex: "Both", apolo_code: "70")

      expect(test_type.reload.apolo_code).to eq("70")
    end

    it "moves the test to a new revision, so a local node hears of it, even with nothing else changed" do
      test_type = create(:test_type)
      revision = test_type.revision

      test_type.update!(apolo_code: "70")

      expect(test_type.reload.revision).to be > revision
      expect(Dictionary.changes_since(revision).map(&:last)).to include(test_type)
    end

    it "does not move the test when the code is the one it already has" do
      test_type = create(:test_type, apolo_code: "70")
      revision = test_type.reload.revision

      test_type.update!(apolo_code: "070")

      expect(test_type.reload.revision).to eq(revision)
    end

    it "is replaced and removed like any other field" do
      test_type = create(:test_type, apolo_code: "70")

      test_type.update!(apolo_code: "71")
      expect(apolo_mappings.pluck(:external_code)).to eq([ "71" ])

      test_type.update!(apolo_code: "")
      expect(test_type.reload.apolo_code).to be_nil
      expect(apolo_mappings).to be_empty
    end

    it "is a positive whole number" do
      test_type = build(:test_type, apolo_code: "7a")

      expect(test_type).not_to be_valid
      expect(test_type.errors[:apolo_code]).to eq([ "tem de ser um número inteiro positivo" ])
      expect(build(:test_type, apolo_code: "0")).not_to be_valid
    end

    it "names one test only" do
      holder = create(:test_type, name: "Hepatite A", apolo_code: "70")
      other = create(:test_type)

      expect(other.update(apolo_code: "70")).to be(false)
      expect(other.errors[:apolo_code]).to eq([ "já é o código rápido de #{holder.national_code} — Hepatite A" ])
    end

    it "is not the number of a panel either" do
      panel = create(:test_panel, name: "Perfil Renal", apolo_code: "9002")
      test_type = create(:test_type)

      expect(test_type.update(apolo_code: "9002")).to be(false)
      expect(test_type.errors[:apolo_code]).to eq([ "já é o código rápido de #{panel.national_code} — Perfil Renal" ])
    end

    it "may be the same number as another test's mLab id" do
      create(:external_mapping, system: "mlab", entity_type: "test_types", external_code: "70",
                                entity_uuid: create(:test_type).uuid)

      expect(create(:test_type, apolo_code: "70").reload.apolo_code).to eq("70")
    end
  end
end
