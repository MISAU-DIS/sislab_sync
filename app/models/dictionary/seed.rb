# frozen_string_literal: true

module Dictionary
  # The dictionary a national node starts life with.
  #
  # It loads the catalogue shipped with the release and publishes it, because a
  # dictionary nobody promoted reaches no laboratory. From then on the
  # dictionary is edited on the national node by hand; this runs once at
  # installation, and again only when a release ships a newer catalogue — which
  # then overwrites the fields it carries, so it is not for a node whose
  # dictionary has moved on by hand.
  #
  # Re-runnable, like the import it wraps: entries are matched by their key in
  # the catalogue, so a second run changes nothing it did the first time.
  class Seed
    ACTOR = "catálogo inicial"

    attr_reader :source, :importer, :promotion

    def initialize(source: nil, actor: ACTOR, skip_blocked: false)
      @source = source || Catalogue.load
      @actor = actor
      @skip_blocked = skip_blocked
    end

    def call
      @importer = CatalogueImporter.new(source: @source).call
      @promotion = Promotion.new(actor: @actor, skip_blocked: @skip_blocked).call

      self
    end

    def published
      Dictionary::ENTITIES.each_key.sum { |entity_type| Dictionary.model_for!(entity_type).active.count }
    end
  end
end
