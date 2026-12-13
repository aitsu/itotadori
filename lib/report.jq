include "locale";
include "matrix";
include "version-report";
# jq 1.8.2 also needs the transitive version functions in the caller scope.
include "composer-version";

def local_rows($filters):
  (map(.package) | unique) as $found
  | map(. + {result: "present"})
    + (if $incomplete == 0 then
         ($packages - $found | map({source: $file, package: ., status: "missing_package", result: "absent"}))
       else [$packages[] as $name | select($filters.packages[$name] // $filters.default)
         | {source:$file, package:$name, status:"unknown", result:"unknown"}] end)
  | sort_by(.package, .composer_section, .version);

def package_statistics:
  group_by(.package)[]
  | (map(select(.result == "present")) | length) as $present
  | (map(select(.result == "absent")) | length) as $absent
  | localized($ENV.ITO_PACKAGE_PRESENT_N_A_UNKNOWN; [(.[0].package), ($present), ($absent), (length - $present - $absent)]);

$selection[0].filters as $filters
| if $file != "" then
  local_rows($filters) as $all
  | {all: $all, stats: []}
else
  (if $packages == [] then [.[] | .snapshots[] | .packages | keys[]] | unique else $packages end) as $names
  | (map(select(.failed)) | length) as $failed
  | (sort_by(.source) | map(matrix($columns[0]; $names; $verify))) as $all
  | {all: $all, stats: [
      localized($ENV.ITO_PROJECTS_TOTAL_COMPLETE_INCOMPLETE; [(length), (length - $failed), ($failed)]),
      (if $packages != [] then $all | package_statistics else empty end)
    ]}
end
| .all |= map(apply_rule($filters.packages[.package] // $filters.default; $verify))
| .stats += [.all | version_statistics]
| (.all | map(select(row_matches)) | length) as $matches
| ([.all[] | (if .stages then .stages[] else . end)
     | select(.version != null and .constraint_status == "unknown")] | length) as $invalid
| (.all | map(select(row_matches or (if has("constraint_status") then $coverage == "--include-missing" else $full end)) | del(.result)
    | if $with_info then . + {project_info:$info[0][.source]} else . end)) as $rows
| {rows: $rows, matches: $matches, invalid_versions:$invalid,
   filtered:($filters.default != null or $filters.packages != {}), statistics: (.stats + [
    localized($ENV.ITO_RESULTS_COMBINATIONS_CHECKED_MATCHES_ROWS_SHOWN; [(.all | length), ($matches), ($rows | length)])
  ])}
