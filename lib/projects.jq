# Use the same identity for user-selected projects and their local metadata.
def project_path($base; $group):
  gsub("^\\s+|\\s+$"; "")
  | if $base != "" then ltrimstr($base + "/") else . end
  | rtrimstr("/") | rtrimstr(".git")
  | if contains("/") then . else ($group + "/" + .) end
  | if test("\\A[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)+\\z") and all(split("/")[]; . != ".." and . != ".")
    then . else error("invalid project path") end;

def project_paths($base; $group):
  [split("\n")[] | select(test("\\S")) | split(",")[] | project_path($base; $group)] | unique;

def project_text:
  if type == "string" and test("\\S") and (test("[[:cntrl:]]") | not)
  then gsub("^\\s+|\\s+$"; "") else error("invalid text field") end;

def project_entry($base; $group):
  if type != "object" or (.path | type) != "string" then error("missing path") else . end
  | (.path | project_path($base; $group)) as $path
  | del(.path, .order) | with_entries(.key as $key | .value |= (
      if ["code","name","client","priority","status","referent","team_lead","project_key","client_contact"] | index($key) then project_text
      elif ["developers","substitutes"] | index($key) then
        if type == "array" then map(project_text) else error("expected a list of people") end
      else error("unknown project field") end))
  | {key:$path, value:.};

# Repeated values of one field are alternatives. Every supplied field must match.
def project_catalog($base; $group; $criteria):
  (if test("\\S") then fromjson else [] end) |
  if type != "array" then error("expected a project list") else map(project_entry($base; $group)) end
  | if (map(.key) | length != (unique | length)) then error("duplicate project") else . end
  | ($criteria | split("\n") | map(select(length > 0) | split("\t")) | group_by(.[0])) as $filters
  | map(.value as $info | select(all($filters[];
      . as $options | $options[0][0] as $field
      | (if $field == "developer" then $info.developers // [] else [$info[$field]] end) as $values
      | any($options[]; .[1] as $expected | $values | index($expected) != null))))
  | from_entries;

def project_headers:
  $ENV.ITO_CODE,$ENV.ITO_PROJECT_NAME,$ENV.ITO_CLIENT,$ENV.ITO_PRIORITY,"Status",$ENV.ITO_PROJECT_OFFICER,$ENV.ITO_TEAM_LEAD,$ENV.ITO_DEVELOPERS,$ENV.ITO_SUBSTITUTES,$ENV.ITO_CLIENT_CONTACT;

def project_cells:
  [.code,.name,.client,.priority,.status,.referent,.team_lead,.developers,.substitutes,.client_contact][]
  | if type == "array" and length > 0 then join(", ") elif type == "string" then . else "–" end;
