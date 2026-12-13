include "version-report";
include "composer-version";
# The label and kind are separate so a branch and stage can share a name.
(if $packages == [] then [.[] | .packages | keys[]] | unique else $packages end) as $names
| [.[] as $obs | $names[] as $name | ($obs.packages[$name]) as $hit
   | ($obs | del(.packages)) + {package:$name,
       status:(if $obs.status == "ok" and $hit == null then "missing_package" else $obs.status end),
       result:(if $hit then "present" else "absent" end)} + ($hit | if . then {version,composer_section} else {} end)
   | apply_rule($selection.filters.packages[$name] // $selection.filters.default; false)
   | if $with_info then . + {project_info:$info[0][.source]} else . end] as $all
| {rows:[$all[] | select(if $coverage == "--include-missing" then true
      elif .constraint != null or $coverage == "--only-present" or $format == "json" then row_matches
      else true end) | del(.result)] | sort_by(.source,.package),
   invalid_versions:([$all[] | select(.version and .constraint_status == "unknown")] | length),
   matches:([$all[] | select(row_matches)] | length),
   filtered:any($all[];has("constraint"))}
