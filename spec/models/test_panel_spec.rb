# frozen_string_literal: true

require "rails_helper"

RSpec.describe TestPanel do
  describe "the quick code" do
    it "is published as an external code, and moves the panel so a local node hears of it" do
      panel = create(:test_panel)
      revision = panel.revision

      panel.update!(apolo_code: "9002")

      expect(panel.reload.apolo_code).to eq("9002")
      expect(panel.revision).to be > revision
      expect(Dictionary::Serializer.call("test_panels", panel)[:external_codes])
        .to eq([ { system: "apolo", code: "9002", merged: false } ])
    end

    it "is removed when left blank" do
      panel = create(:test_panel, apolo_code: "9002")

      panel.update!(apolo_code: "")

      expect(panel.reload.apolo_code).to be_nil
    end

    it "is a positive whole number" do
      panel = build(:test_panel, apolo_code: "P2")

      expect(panel).not_to be_valid
      expect(panel.errors[:apolo_code]).to eq([ "tem de ser um número inteiro positivo" ])
    end

    it "is not the number of a test or of another panel" do
      test_type = create(:test_type, name: "Ureia", apolo_code: "40")
      other = create(:test_panel, name: "Perfil Renal", apolo_code: "9002")
      panel = create(:test_panel)

      expect(panel.update(apolo_code: "40")).to be(false)
      expect(panel.errors[:apolo_code]).to eq([ "já é o código rápido de #{test_type.national_code} — Ureia" ])

      expect(panel.update(apolo_code: "9002")).to be(false)
      expect(panel.errors[:apolo_code]).to eq([ "já é o código rápido de #{other.national_code} — Perfil Renal" ])
    end
  end
end
