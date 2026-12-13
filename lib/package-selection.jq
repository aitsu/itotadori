include "composer-version";

def package_name: "[a-zA-Z0-9][a-zA-Z0-9._-]*/[a-zA-Z0-9][a-zA-Z0-9._-]*";

# A comma followed by another package starts a list entry. Other commas
# remain in the Composer AND expression (e.g. vendor/name:>=1,<2).
def entries:
  splits(",\\s*(?=" + package_name + "(?:\\s*[:,]|\\s*$))") | cv_trim
  | (capture("\\A(?<name>" + package_name + ")(?::(?<constraint>.+))?\\z")
     // error("invalid package entry"));

def rule:
  cv_trim | {text:., groups:cv_compile};

([$cli | split("\n")[] | entries] +
 [$list | split("\n")[] | select(test("\\S")) | entries])
| group_by(.name) | map({
    name:.[0].name, rules:([.[].constraint | strings | cv_trim] | unique)
  })
| if any(.[]; (.rules|length) > 1) then error("conflicting package constraints") else . end
| {names:map(.name), filters:{
    default:(if $constraint == "" then null else $constraint | rule end),
    packages:(map(select(.rules != []) | {key:.name, value:(.rules[0] | rule)}) | from_entries)
  }}
