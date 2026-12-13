include "projects";

# Keep values out of diagnostics. Only the file, structural keys and value types
# identify a bad entry; JSON quoting preserves punctuation in path components.
def builder_path($path):
  reduce $path[] as $part ("";
    if ($part | type) == "number" then . + "[\($part)]"
    elif $part | test("^[A-Za-z_][A-Za-z0-9_-]*$") then
      (if . == "" then "" else . + "." end) + $part
    else . + "[" + ($part | tojson) + "]" end)
  | if length == 0 then "$" else . end;

def received:
  if . == "" then $ENV.ITO_EMPTY_STRING
  else {object:$ENV.ITO_TYPE_OBJECT, array:$ENV.ITO_TYPE_ARRAY, number:$ENV.ITO_TYPE_NUMBER,
        string:$ENV.ITO_TYPE_STRING, boolean:$ENV.ITO_TYPE_BOOLEAN, "null":"null"}[type] end;

def builder_problem($path; $expected; $received):
  # CLI/environment branch lists use the same rules without a builders file.
  if $path == null then error($ENV.ITO_INVALID_PROFILE) else
    ($path[0] == "stages" or $path[2] == "stages") as $stage
    | [(if $stage then $ENV.ITO_INVALID_STAGE_DEFINITION else $ENV.ITO_INVALID_BUILDERS_CONFIGURATION end),
       ($ENV.ITO_DIAGNOSTIC_FILE + " " + $ARGS.named.builders_file),
       ($ENV.ITO_DIAGNOSTIC_PATH + " " + builder_path($path)),
       ($ENV.ITO_DIAGNOSTIC_EXPECTED + " " + $expected),
       ($ENV.ITO_DIAGNOSTIC_RECEIVED + " " + $received),
       (if $stage then $ENV.ITO_SHARED_SOURCE_BRANCH_HINT else empty end)]
    | join("\n") + "\n" | halt_error(22)
  end;

def builder_object($path):
  if type == "object" then . else builder_problem($path; $ENV.ITO_TYPE_OBJECT; received) end;

def builder_projects:
  if has("projects") then .projects | builder_object(["projects"]) else {} end;

def builder_fields($path; $keys):
  builder_object($path)
  | if (keys - $keys) == [] then .
    else builder_problem($path; ($keys | join(", ")); $ENV.ITO_UNKNOWN_CONFIGURATION_FIELD) end;

def profile_text($path):
  if type == "string" and length > 0 and (test("^[[:space:]]|[[:space:]]$|[[:cntrl:]]") | not)
  then .
  else builder_problem($path; $ENV.ITO_NONEMPTY_TEXT;
      if type == "string" and length > 0 then $ENV.ITO_INVALID_WHITESPACE else received end)
  end;

def branch_list($path):
  if type != "array" then builder_problem($path; $ENV.ITO_TYPE_ARRAY; received)
  else to_entries | map(.key as $index | .value | profile_text(if $path then $path + [$index] else null end))
    | if length == (unique | length) then .
      else builder_problem($path; $ENV.ITO_UNIQUE_BRANCH_NAMES; $ENV.ITO_DUPLICATE_BRANCH_NAME) end
  end;

def stage_definition($path):
  builder_fields($path; ["source_branch","job"])
  | reduce ("source_branch","job") as $key (.;
      if $key == "job" and (.job | type) == "array" then
        .job |= (if length == 0 then builder_problem($path + ["job"]; $ENV.ITO_EXPECTED_A_NONEMPTY_LIST_OF_JOB_NAMES; received)
                 else to_entries | map(.key as $i | .value | profile_text($path + ["job",$i])) | unique end)
      elif has($key) then .[$key] |= profile_text($path + [$key])
      else builder_problem($path + [$key]; $ENV.ITO_NONEMPTY_TEXT; $ENV.ITO_MISSING_FIELD) end);

def stage_map($path):
  builder_object($path)
  | with_entries((.key | profile_text($path)) as $stage | select(.value != null)
      | .value |= stage_definition($path + [$stage]));

def build_profiles:
  (if has("stages") then .stages | stage_map(["stages"]) else {} end) as $defaults
  | (if has("profiles") then .profiles | builder_object(["profiles"]) else {} end
     | with_entries((.key | profile_text(["profiles"])) as $name | ["profiles",$name] as $path
       | .value |= (builder_fields($path; ["branches","stages"])
         | if has("branches") then .branches |= branch_list($path + ["branches"]) else . end
         | if has("stages") then .stages |= stage_map($path + ["stages"]) else . end))) as $profiles
  | {defaults:$defaults, profiles:$profiles};

def project_profile($config; $path):
  (if has("profile") then (.profile | profile_text($path + ["profile"])) as $name
   | $config.profiles[$name] // builder_problem($path + ["profile"]; $ENV.ITO_DEFINED_PROFILE; $ENV.ITO_UNKNOWN_PROFILE)
   else {} end) as $profile
  | (if has("branches") then .branches | branch_list($path + ["branches"]) else $profile.branches end) as $branches
  | ($profile.stages // $config.defaults) as $base
  | (if has("stages") then .stages | builder_object($path + ["stages"]) else {} end) as $updates
  | reduce ($updates | to_entries[]) as $item ($base; ($item.key | profile_text($path + ["stages"])) as $name
      | ($path + ["stages",$name]) as $stage_path
      | if $item.value == null then del(.[$name])
        else ($item.value | builder_object($stage_path)) as $override
          | .[$name] = (((.[$name] // {}) + $override) | stage_definition($stage_path)) end)
  | {stages:., branches:$branches};

def mapping:
  if type == "object" then . else error($ENV.ITO_EXPECTED_AN_OBJECT) end;

def fields($allowed):
  mapping | if (keys - $allowed) == [] then . else error($ENV.ITO_UNKNOWN_CONFIGURATION_FIELD) end;

def optional_map($key):
  if has($key) then .[$key] | mapping else {} end;

def job_names($path):
  if type == "array" and length > 0 then
    to_entries | map(.key as $i | .value | . as $job | try project_text
      catch ($job | builder_problem($path + [$i]; $ENV.ITO_NONEMPTY_TEXT; received)))
  else builder_problem($path; $ENV.ITO_EXPECTED_A_NONEMPTY_LIST_OF_JOB_NAMES; received) end
  | reduce .[] as $job ([]; if index($job) then . else . + [$job] end);

def member_name($members):
  project_text | $members[.] // error($ENV.ITO_UNKNOWN_PERSON_ID_IN_TEAM_MEMBERS);

def roles($members):
  fields(["referent","team_lead","developers","substitutes"])
  | with_entries(if .key == "developers" or .key == "substitutes" then
      .value |= (if type == "array" then map(member_name($members)) else error($ENV.ITO_EXPECTED_A_LIST_OF_PERSON_IDS) end)
    else .value |= member_name($members) end);

def assignments($projects):
  optional_map("projects")
  | if (keys - ($projects | keys)) == [] then . else error($ENV.ITO_UNKNOWN_PROJECT_KEY_IN_A_COMPANION_FILE) end;

def manifest:
  fields(["files","projects"])
  | .projects |= mapping
  | .files = (optional_map("files") | fields(["team_members","clients","builders"]));

def join_catalog($team; $clients; $builders):
  .projects as $projects
  | ($team | fields(["members","projects"]) | optional_map("members") | map_values(project_text)) as $members
  | ($clients | fields(["clients","projects"]) | optional_map("clients")
      | map_values(fields(["contact"]) | map_values(project_text))) as $contacts
  | ($team | assignments($projects) | map_values(roles($members))) as $roles
  # Older client catalogs can contain per-project orders. Check their structure only.
  | ($clients | assignments($projects) | map_values(fields(["order"]))) as $_legacy_orders
  | ($builders | builder_fields([]; ["jobs","projects","stages","profiles"]) | build_profiles) as $config
  | ($builders | builder_projects
    | with_entries(["projects",.key] as $path
      | if $projects | has($path[1]) then .
        else builder_problem($path; $ENV.ITO_KNOWN_PROJECT_KEY; $ENV.ITO_UNKNOWN_PROJECT_KEY) end
      | .value |= (builder_fields($path; ["jobs","profile","stages","branches"])
        | {scan_plan:project_profile($config; $path)}
          + (if has("jobs") then {jobs:(.jobs | job_names($path + ["jobs"]))} else {} end)))) as $overrides
  | {stages:$config.defaults, has_profiles:($builders | has("profiles") or has("stages") or any(.projects[]?; has("branches") or has("stages") or has("profile"))),
     jobs: ($builders | if has("jobs") then .jobs | job_names(["jobs"]) else null end),
     projects: [$projects | to_entries[] | .key as $key
       | ([$key | capture("\\A(?<client>.+) \\((?<name>[^()]+)\\)\\z")][0]
          // error($ENV.ITO_SPECIFY_THE_PROJECT_KEY_AS_CLIENT_PROJECT) | map_values(project_text)) as $identity
       | .value | fields(["path","code","priority","status"]) | map_values(project_text)
       | if has("path") then . else error($ENV.ITO_GITLAB_PATH_MISSING) end
       | . + $identity + {project_key:$key} + $roles[$key] + $overrides[$key]
       | if $contacts[$identity.client].contact then .client_contact = $contacts[$identity.client].contact else . end]};
