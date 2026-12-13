def lock_packages($packages):
  if type != "object" or (has("packages") or has("packages-dev") | not)
  then error("expected a Composer lock") else . end
  | . as $lock
  | ("packages", "packages-dev") as $key
  | select($lock | has($key))
  | $lock[$key]
  | if type != "array" then error("expected a package list") else .[] end
  | if type != "object" or (.name | type) != "string" or (.version | type) != "string"
    then error("expected a package name and version") else . end
  | .name as $name
  | select(if $packages == [] then .type == "drupal-module" else ($packages | index($name)) != null end)
  | {package: .name, version, composer_section: $key};
