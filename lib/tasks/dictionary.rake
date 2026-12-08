# frozen_string_literal: true

# Loading and publishing the national dictionary. Only the national node owns
# it, so these refuse to run anywhere else.
#
#   bin/rails dictionary:seed                   # the shipped catalogue -> a new national node
#   bin/rails dictionary:quality
#   ACTOR="Kelven" SKIP_BLOCKED=1 bin/rails dictionary:promote
#   bin/rails dictionary:status
#   bin/rails dictionary:apolo_codes            # what it would add; APPLY=1 to add it
#   bin/rails dictionary:merged_names           # what it would fill in; APPLY=1 to fill it in

namespace :dictionary do
  task national_only: :environment do
    next if SislabSync.national?

    abort "The dictionary is owned by the national node; this node is running in #{SislabSync.mode} mode."
  end

  desc "Load the catalogue shipped with the release onto a new national node and publish it (ACTOR=..., SKIP_BLOCKED=1)"
  task seed: :national_only do
    seed = Dictionary::Seed.new(
      source: Dictionary::Catalogue.load(ENV.fetch("CATALOGUE", Dictionary::Catalogue::DEFAULT_PATH)),
      actor: ENV["ACTOR"].presence || Dictionary::Seed::ACTOR,
      skip_blocked: ENV["SKIP_BLOCKED"].present?
    )

    puts "Reading from #{seed.source.describe}"
    seed.call

    puts "\nImported:"
    puts seed.importer.summary

    print_skipped(seed.importer)

    puts "\nPublished:"
    puts seed.promotion.summary

    Rake::Task["dictionary:quality"].invoke
  end

  desc "Add the catalogue's Apolo codes to the tests of a node already seeded (dry run; APPLY=1 to write)"
  task apolo_codes: :national_only do
    codes = Dictionary::ApoloCodes.new(
      source: Dictionary::Catalogue.load(ENV.fetch("CATALOGUE", Dictionary::Catalogue::DEFAULT_PATH)),
      apply: ENV["APPLY"].present?
    ).call

    puts(codes.apply? ? "Apolo codes written:" : "Apolo codes (dry run, nothing written; APPLY=1 to write):")
    puts codes.summary
    puts "\nRevision now #{Dictionary.cursor}" if codes.apply? && codes.count(:added).positive?
  end

  desc "Give the merged mLab ids of a node already seeded the names they had in mLab (dry run; APPLY=1 to write)"
  task merged_names: :national_only do
    names = Dictionary::MergedNames.new(
      source: Dictionary::Catalogue.load(ENV.fetch("CATALOGUE", Dictionary::Catalogue::DEFAULT_PATH)),
      apply: ENV["APPLY"].present?
    ).call

    puts(names.apply? ? "Merged id names written:" : "Merged id names (dry run, nothing written; APPLY=1 to write):")
    puts names.summary
    puts "\nRevision now #{Dictionary.cursor}" if names.apply? && names.count(:added).positive?
  end

  desc "Write the dictionary quality report to tmp/dictionary_quality.csv"
  task quality: :national_only do
    report = Dictionary::QualityReport.new
    path = report.write_csv

    puts "\nQuality report: #{path}"

    if report.rows.empty?
      puts "  no issues found"
    else
      report.counts.each { |issue, count| puts format("  %-38s %5d", issue, count) }
      puts format("  %-38s %5d", "total", report.rows.length)
    end
  end

  desc "Promote every draft to active (ACTOR required, SKIP_BLOCKED=1 to hold back unusable tests)"
  task promote: :national_only do
    actor = ENV["ACTOR"].presence || abort("Set ACTOR to the person accepting these entries.")

    promotion = Dictionary::Promotion.new(
      actor: actor,
      skip_blocked: ENV["SKIP_BLOCKED"].present?
    ).call

    puts "Promoted by #{actor}:"
    puts promotion.summary
  end

  desc "Pull the dictionary from the national node (local nodes only)"
  task pull: :environment do
    abort "Only a local node pulls the dictionary; this node is national." unless SislabSync.local?

    puller = Dictionary::Puller.from_env.call
    puts "Pulled: #{puller.summary}"

    cursor = SyncCursor.for(SyncCursor::DICTIONARY)
    puts "Cursor: #{cursor.value} (last synced #{cursor.last_synced_at})"
  end

  desc "Show what the dictionary currently holds"
  task status: :environment do
    if SislabSync.local?
      cursor = SyncCursor.for(SyncCursor::DICTIONARY)
      puts "Pulled up to: #{cursor.value} (last synced #{cursor.last_synced_at || 'never'})"
      puts "Last error:   #{cursor.last_error}" if cursor.last_error.present?
    else
      puts "Cursor: #{Dictionary.cursor}"
    end

    puts format("%-16s %8s %8s %8s", "entity", "draft", "active", "retired")

    Dictionary::ENTITIES.each_key do |entity_type|
      model = Dictionary.model_for!(entity_type)
      puts format("%-16s %8d %8d %8d", entity_type, model.drafts.count, model.active.count, model.retired.count)
    end
  end

  # Rows the importer would not take, named so the catalogue can be corrected.
  def print_skipped(importer)
    return if importer.skipped.empty?

    puts "\nSkipped:"
    importer.skipped.each do |skip|
      puts format("  %-16s id=%-8s %s", skip[:entity_type], skip[:external_code], skip[:reason])
    end
  end
end
