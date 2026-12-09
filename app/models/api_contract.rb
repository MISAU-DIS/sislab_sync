# frozen_string_literal: true

# The published API contract — docs/sislab-sync/openapi.yaml — and the little
# that is needed to read it.
#
# The file describes the whole system. A node serves only its own half: an
# integrator pointed at a laboratory node should not find the national node's
# endpoints in the reference and go looking for routes that are not there. Which
# half is which comes from `x-node-mode` on each operation, the same distinction
# config/routes.rb draws when it decides what to route at all.
#
# This is also what the suite validates responses against, so there is one
# reader of the document rather than one for the app and one for the specs.
class ApiContract
  PATH = Rails.root.join("docs/sislab-sync/openapi.yaml")

  # The verbs that carry an operation. Anything else under a path item —
  # `parameters`, `summary` — is not one.
  VERBS = %w[get put post delete options head patch trace].freeze

  # Everything the contract speaks for. The operator interface, the container
  # health check and the assets are outside it and none of its business.
  #
  # The FHIR façade is inside it. Its resources are standardised by HL7 and the
  # document describes them only as far as this node guarantees them — but the
  # *operations* are described in full, which is what makes the cross-check
  # against the router work in both directions. Without that, a FHIR route added
  # and documented nowhere would fail nothing.
  DOCUMENTED_PREFIXES = [ "/api/v3/", "/fhir/r4" ].freeze

  # The marker on the line after a `## ` heading of info.description that
  # keeps the section to one kind of node. See .this_node.
  SECTION_MODE = /\A<!-- x-node-mode: (local|national) -->\z/

  class DuplicateKey < StandardError; end

  def self.documented?(path)
    DOCUMENTED_PREFIXES.any? { |prefix| path.start_with?(prefix) }
  end

  Operation = Struct.new(:template, :verb, :definition, keyword_init: true) do
    def node_mode = definition["x-node-mode"]
    def scope = definition["x-scope"]
    def id = definition["operationId"]
    def summary = definition["summary"]
    def description = definition["description"]
    def tag = definition.fetch("tags", []).first
    def responses = definition.fetch("responses", {})
    def parameters = definition.fetch("parameters", [])
    def authenticated? = definition["security"] != []
    def to_s = "#{verb} #{template}"

    # `/api/v3/orders/{tracking_number}` against `/api/v3/orders/HCM26000123`.
    def matches?(path)
      @pattern ||= begin
        segments = template.split("/", -1).map do |segment|
          segment.start_with?("{") ? "[^/]+" : Regexp.escape(segment)
        end

        /\A#{segments.join('/')}\z/
      end

      @pattern.match?(path)
    end
  end

  class << self
    # The whole document, as written. Re-read in development so that editing the
    # contract does not need a restart; read once anywhere else.
    def source
      return load_document if Rails.env.development?

      @source ||= load_document
    end

    # What this node answers, and nothing else: its operations, the tags that
    # group them, the introduction sections that concern its mode, the
    # components those operations reach, and — when the request is known — the
    # node itself as the server to try them against.
    def this_node(server_url: nil)
      document = source
      paths = paths_here(document)
      tags = paths.values.flat_map { |item| item.slice(*VERBS).values.flat_map { |op| op.fetch("tags", []) } }.uniq

      served = document.merge(
        "info" => document.fetch("info").merge("description" => description_here(document.dig("info", "description"))),
        "tags" => document.fetch("tags", []).select { |tag| tag["name"].in?(tags) },
        "paths" => paths
      )
      served["servers"] = [ { "url" => server_url, "description" => "Este nó" } ] if server_url
      served.merge("components" => components_reached(served))
    end

    # Concrete paths first. `/dictionary/changes` and `/dictionary/{entity_type}`
    # both match the same request, and only one of them is right.
    def operations(document = source)
      document.fetch("paths").flat_map do |template, item|
        item.slice(*VERBS).map do |verb, definition|
          Operation.new(template: template, verb: verb.upcase, definition: definition)
        end
      end.sort_by { |operation| operation.template.count("{") }
    end

    def operation_for(verb, path, document = source)
      operations(document).find { |operation| operation.verb == verb.to_s.upcase && operation.matches?(path) }
    end

    def runs_here?(operation)
      mode_here?(operation.node_mode)
    end

    # `local`, `national`, or anything else — `both`, or nothing said — for
    # every node.
    def mode_here?(mode)
      case mode
      when "local" then SislabSync.local?
      when "national" then SislabSync.national?
      else true
      end
    end

    # Reads the contract, refusing a key that appears twice in one mapping.
    # Plain YAML keeps the last of the two without a word, which is how a
    # half-rewritten operation can sit in the file looking like documentation
    # while the one that is served is another.
    def parse(text, filename: PATH.to_s)
      tree = Psych.parse(text, filename: filename)
      refuse_duplicate_keys!(tree, filename)

      YAML.safe_load(text, filename: filename)
    end

    # Every `$ref` under a node, once each.
    def references(node, found = Set.new)
      case node
      when Hash
        found << node["$ref"] if node["$ref"].is_a?(String)
        node.each_value { |value| references(value, found) }
      when Array
        node.each { |value| references(value, found) }
      end

      found
    end

    # Follows a local `#/...` pointer. The document uses no others: a contract
    # that has to be fetched from somewhere else to be read is not one an
    # integrator can rely on having.
    def resolve(node, document = source)
      pointer = node.is_a?(Hash) ? node["$ref"] : nil
      return node if pointer.nil?

      resolve(pointer.delete_prefix("#/").split("/").reduce(document) { |target, key| target.fetch(key) }, document)
    end

    # One schema flattened for reading: references followed, `allOf` merged into
    # a single set of properties. Composition is how the document avoids saying
    # the same thing four times; it is not how anyone wants to read it.
    def expand(schema, document = source)
      schema = resolve(schema, document)
      return {} unless schema.is_a?(Hash)
      return schema unless schema.key?("allOf")

      schema.fetch("allOf").reduce(schema.except("allOf")) do |merged, part|
        part = expand(part, document)

        merged.merge(part) do |key, ours, theirs|
          case key
          when "properties" then ours.merge(theirs)
          when "required" then Array(ours) | Array(theirs)
          # The outer schema is the one that was written about this use of the
          # composed shape, so where both say something, it wins.
          else ours
          end
        end
      end
    end

    private

    def load_document
      parse(File.read(PATH))
    end

    def refuse_duplicate_keys!(node, filename)
      if node.is_a?(Psych::Nodes::Mapping)
        node.children.each_slice(2).group_by { |key, _| key.value }.each do |key, pairs|
          next if pairs.one?

          lines = pairs.map { |pair_key, _| pair_key.start_line + 1 }
          raise DuplicateKey, "#{filename}: #{key.inspect} appears #{pairs.size} times (lines #{lines.join(', ')})"
        end
      end

      Array(node.children).each { |child| refuse_duplicate_keys!(child, filename) }
    end

    def paths_here(document)
      document.fetch("paths").filter_map do |template, item|
        kept = item.select do |key, definition|
          !key.in?(VERBS) || runs_here?(Operation.new(template: template, verb: key, definition: definition))
        end

        [ template, kept ] if kept.any? { |key, _| key.in?(VERBS) }
      end.to_h
    end

    # The introduction, without the `## ` sections marked for the other mode. A
    # section is marked by `<!-- x-node-mode: local -->` (or `national`) on the
    # line after its heading; the marker itself is not served.
    def description_here(description)
      return description if description.blank?

      sections = description.lines.slice_before { |line| line.start_with?("## ") }
      sections.filter_map do |lines|
        mode = lines.second&.strip&.match(SECTION_MODE)&.[](1)
        next lines.join if mode.nil?
        next unless mode_here?(mode)

        [ lines.first, *lines.drop(2) ].join
      end.join
    end

    # The components the served document still points at, followed through
    # the components themselves: a schema reached only through another schema
    # is as much in use as one an operation names. Security schemes are named
    # by security requirements rather than referenced, and are kept by name.
    def components_reached(document)
      components = document.fetch("components", {})
      reached = Set.new
      pending = references(document.except("components")).to_a

      while (pointer = pending.shift)
        next if reached.include?(pointer)

        reached << pointer
        type, name = pointer.delete_prefix("#/components/").split("/", 2)
        target = components.dig(type, name)
        pending.concat(references(target).to_a) if target
      end

      schemes = security_schemes_named(document)
      components.filter_map do |type, entries|
        kept = if type == "securitySchemes"
                 entries.slice(*schemes)
        else
                 entries.select { |name, _| reached.include?("#/components/#{type}/#{name}") }
        end

        [ type, kept ] if kept.any?
      end.to_h
    end

    def security_schemes_named(document)
      requirements = Array(document["security"]) +
                     document.fetch("paths").values.flat_map { |item| item.slice(*VERBS).values }
                             .flat_map { |operation| Array(operation["security"]) }

      requirements.flat_map(&:keys).uniq
    end
  end
end
