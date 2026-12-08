# frozen_string_literal: true

require "rails_helper"

RSpec.describe Dictionary::MergedNames do
  let(:source) { CatalogueFixture.load }

  # A node seeded from a catalogue that did not carry the names yet.
  def seed_without_names
    Dictionary::Seed.new(source: source.replace(:merged_names, {}), actor: "spec").call
  end

  def run(apply:, from: source)
    described_class.new(source: from, apply: apply).call
  end

  def merged(code)
    ExternalMapping.published.merged.find_by(system: "mlab", entity_type: "indicators", external_code: code)
  end

  def hemoglobin = Indicator.find_by(uuid: merged("9").entity_uuid)

  before { seed_without_names }

  it "only reports what it would fill in unless asked to write" do
    cursor = Dictionary.cursor

    result = run(apply: false)

    expect(result.changes.map { |change| [ change.outcome, change.entity_type, change.code, change.name ] })
      .to eq([ [ :added, "indicators", "9", "HGB" ] ])
    expect(merged("9").external_name).to be_nil
    expect(Dictionary.cursor).to eq(cursor)
    expect(result.summary).to include("1 a preencher")
  end

  it "fills in the names and republishes the entries they belong to, and no others" do
    cursor = Dictionary.cursor

    run(apply: true)

    expect(merged("9").external_name).to eq("HGB")
    expect(Dictionary.changes_since(cursor).map { |(_, record)| record.uuid }).to eq([ hemoglobin.uuid ])
  end

  it "publishes the name with the code" do
    run(apply: true)

    expect(Dictionary::Serializer.call("indicators", hemoglobin)[:external_codes])
      .to include({ system: "mlab", code: "9", merged: true, name: "HGB" })
  end

  it "changes nothing the second time" do
    run(apply: true)
    cursor = Dictionary.cursor

    result = run(apply: true)

    expect(result.count(:unchanged)).to eq(1)
    expect(result.count(:added)).to eq(0)
    expect(Dictionary.cursor).to eq(cursor)
  end

  it "leaves alone, and reports, a code that already has another name" do
    merged("9").update!(external_name: "Hb")

    result = run(apply: true)

    expect(result.changes.first.outcome).to eq(:conflict)
    expect(result.changes.first.detail).to eq("o código já tem o nome Hb")
    expect(merged("9").external_name).to eq("Hb")
  end

  it "reports a name for an id this node does not hold as merged" do
    result = run(apply: true, from: source.replace(:merged_names, { indicators: { "77": "XX" } }))

    expect(result.changes.first.outcome).to eq(:missing)
    expect(ExternalMapping.where(external_code: "77")).to be_empty
  end
end
