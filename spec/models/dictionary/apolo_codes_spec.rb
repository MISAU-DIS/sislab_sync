# frozen_string_literal: true

require "rails_helper"

RSpec.describe Dictionary::ApoloCodes do
  let(:source) { CatalogueFixture.load }

  # A node seeded from a catalogue that did not carry Apolo codes yet.
  def seed_without_codes
    rows = source.test_types.map { |row| row.except(:apolo_code) }
    Dictionary::Seed.new(source: source.replace(:test_types, rows), actor: "spec").call
  end

  def run(apply:)
    described_class.new(source: source, apply: apply).call
  end

  def test_type(name) = TestType.find_by(name: name)

  before { seed_without_codes }

  it "only reports what it would add unless asked to write" do
    cursor = Dictionary.cursor

    result = run(apply: false)

    expect(result.changes.map { |change| [ change.outcome, change.name, change.code ] }).to contain_exactly(
      [ :added, "Hemograma completo", "1" ], [ :added, "Urina II", "400" ]
    )
    expect(ExternalMapping.where(system: "apolo")).to be_empty
    expect(Dictionary.cursor).to eq(cursor)
    expect(result.summary).to include("2 a acrescentar")
  end

  it "adds the codes and republishes the tests that gained one, and no others" do
    cursor = Dictionary.cursor

    run(apply: true)

    expect(test_type("Hemograma completo").apolo_code).to eq("1")
    expect(test_type("Urina II").apolo_code).to eq("400")
    expect(Dictionary.changes_since(cursor).map { |(_, record)| record.name })
      .to contain_exactly("Hemograma completo", "Urina II")
  end

  it "changes nothing the second time" do
    run(apply: true)
    cursor = Dictionary.cursor

    result = run(apply: true)

    expect(result.count(:unchanged)).to eq(2)
    expect(result.count(:added)).to eq(0)
    expect(Dictionary.cursor).to eq(cursor)
  end

  it "leaves alone, and reports, a test that already has another code" do
    test_type("Urina II").update!(apolo_code: "401")

    result = run(apply: true)

    conflict = result.changes.find { |change| change.name == "Urina II" }
    expect(conflict.outcome).to eq(:conflict)
    expect(conflict.detail).to eq("o teste já tem o código Apolo 401")
    expect(test_type("Urina II").apolo_code).to eq("401")
  end

  it "leaves alone, and reports, a code that already belongs to another test" do
    other = create(:test_type, name: "Outro", apolo_code: "400")

    result = run(apply: true)

    conflict = result.changes.find { |change| change.name == "Urina II" }
    expect(conflict.outcome).to eq(:conflict)
    expect(conflict.detail).to eq("o código já é de #{other.national_code} — Outro")
    expect(test_type("Urina II").apolo_code).to be_nil
    expect(test_type("Hemograma completo").apolo_code).to eq("1")
  end

  it "finds a test by its name when it was not created from the catalogue" do
    ExternalMapping.where(system: "mlab", entity_type: "test_types", external_code: "1").delete_all

    run(apply: true)

    expect(test_type("Hemograma completo").apolo_code).to eq("1")
  end

  it "reports a row no test answers to" do
    test_type("Urina II").retire!
    ExternalMapping.where(system: "mlab", entity_type: "test_types", external_code: "2").delete_all

    result = run(apply: false)

    expect(result.changes.find { |change| change.name == "Urina II" }.outcome).to eq(:missing)
  end
end
