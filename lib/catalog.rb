# Read local configuration as YAML data. Scalars stay literal, including codes
# such as 001. Reject aliases, tags and duplicate keys before joining records.
require 'psych'
require 'json'

class CatalogError < StandardError; end

# Stage definitions and their required fields distinguish null from the name "null".
def stage_slot?(path)
  field = %w[projects profiles].include?(path.first) ? path.drop(2) : path
  field.first == 'stages' &&
    (field.size == 2 || (field.size == 3 && %w[source_branch job].include?(field.last)))
end

def yaml_value(node, path = [])
  if (node.respond_to?(:tag) && node.tag) || (node.respond_to?(:anchor) && node.anchor)
    raise CatalogError, ENV.fetch("ITO_TAGS_AND_ANCHORS_ARE_NOT_SUPPORTED")
  end
  case node
  when Psych::Nodes::Scalar
    return nil if node.plain && ['null', 'Null', 'NULL', '~', ''].include?(node.value) && stage_slot?(path)
    node.value
  when Psych::Nodes::Sequence
    node.children.map { |item| yaml_value(item) }
  when Psych::Nodes::Mapping
    node.children.each_slice(2).each_with_object({}) do |(key_node, value), result|
      key = yaml_value(key_node)
      raise CatalogError, ENV.fetch("ITO_INVALID_OR_DUPLICATE_YAML_KEY") unless key.is_a?(String) && !key.empty? && !result.key?(key) && key != '<<'
      result[key] = yaml_value(value, path + [key])
    end
  else
    raise CatalogError, ENV.fetch("ITO_EXPECTED_A_MAPPING_LIST_OR_TEXT")
  end
end

begin
  docs = Psych.parse_stream(File.read(ARGV.fetch(0), encoding: 'bom|utf-8')).children
  raise CatalogError, ENV.fetch("ITO_EXPECTED_EXACTLY_ONE_YAML_DOCUMENT") unless docs.size == 1
  puts JSON.generate(yaml_value(docs.first.root))
rescue Psych::SyntaxError => e
  abort ENV.fetch("ITO_ITOTADORI_YAML_CATALOG_INVALID_YAML_ON_LINE_S") % e.line
rescue CatalogError => e
  abort ENV.fetch("ITO_ITOTADORI_YAML_CATALOG_S") % e.message
rescue SystemCallError, EncodingError, ArgumentError
  abort ENV.fetch("ITO_YAML_PATH_OR_ENCODING_INVALID")
end
