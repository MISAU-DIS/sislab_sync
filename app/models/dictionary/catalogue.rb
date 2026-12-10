# frozen_string_literal: true

module Dictionary
  # The catalogue shipped with the release: the dictionary a national node
  # starts life with.
  #
  # The national node is the only author of the dictionary. This file is where
  # that authorship begins — a curated list of sections, specimens, tests, the
  # indicators each test reports and their LOINC codes, and the reasons a
  # sample is refused — and from the moment it
  # is loaded every change is made on the national node and travels to the
  # laboratories down the feed. Nothing reads a laboratory system to build it.
  #
  #   bin/rails dictionary:seed   # this file -> the node's dictionary
  #
  # Each row carries an `id`, which is its key inside the file: links and
  # ranges point at it, and the importer remembers it so that loading a newer
  # catalogue updates the entries an older one created instead of duplicating
  # them. The ids are the ones the rows had in mLab, where the catalogue was
  # first taken from, which is what lets a laboratory still running mLab be
  # translated to national codes.
  #
  # A row marked `"national_only": true` is an entry created on the national
  # node that mLab never had. Its `id` is not an mLab id but the national code
  # the entry has there (e.g. "MOZ-TI-0261"), and links and ranges point at it
  # by that string. The importer files no mLab code for it, finds it again by
  # that national code, and creates it only if the sequence gives it that very
  # code — so it has to be listed after every row created before it on the
  # national node. Integer ids are always mLab ids; such rows never carry one.
  #
  # A test row may carry an `apolo_code`: the number the Apolo system at the
  # Hospital Central de Maputo gives that test. It is published as an external
  # code beside the national one, and never stands in for it.
  #
  # `merged_ids` lists the mLab ids that have no row here because the catalogue
  # keeps their measurement under another row, and names that row. A result a
  # laboratory files under the old id belongs to the entry of the row named.
  # `merged_names` gives, beside it, the name each of those ids had in mLab: a
  # laboratory reads it to confirm that its own row under that id is the one
  # that was merged. A catalogue without the block simply names none.
  class Catalogue
    class Missing < StandardError; end

    DEFAULT_PATH = "db/dictionary/catalogue.json"

    # Everything a catalogue holds, in the order the importer reads it.
    ENTITIES = %i[
      departments specimen_types drugs organisms organism_drug_links
      indicators indicator_ranges test_types
      test_type_indicator_links test_type_specimen_links test_type_organism_links
      test_panels test_panel_test_type_links
      rejection_reasons
    ].freeze

    def self.available?(path = self::DEFAULT_PATH)
      Rails.root.join(path).exist?
    end

    def self.load(path = self::DEFAULT_PATH)
      file = Rails.root.join(path)
      raise Missing, "There is no catalogue at #{path}." unless file.exist?

      new(JSON.parse(file.read, symbolize_names: true), path: path)
    end

    def initialize(data, path: nil)
      @data = data
      @path = path
    end

    def describe
      loinc = @data.dig(:meta, :loinc_version)

      [ @path || "catálogo", ("(LOINC #{loinc})" if loinc) ].compact.join(" ")
    end

    ENTITIES.each do |entity|
      define_method(entity) { rows(entity) }
    end

    # { "indicators" => { "524" => "205" }, ... }: the id that went away, and
    # the row that stands for it now.
    def merged_ids
      (@data[:merged_ids] || {}).to_h do |entity_type, pairs|
        [ entity_type.to_s, pairs.to_h { |merged, kept| [ merged.to_s, kept.to_s ] } ]
      end
    end

    # { "indicators" => { "484" => "AMS" }, ... }: the name an id that went
    # away had in mLab.
    def merged_names
      (@data[:merged_names] || {}).to_h do |entity_type, names|
        [ entity_type.to_s, names.to_h { |merged, name| [ merged.to_s, name.to_s.strip ] }.reject { |_, name| name.empty? } ]
      end
    end

    private

    def rows(name)
      Array(@data[name.to_sym]).map(&:dup)
    end
  end
end
