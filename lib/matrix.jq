# Only confirmed branch absence permits a fallback. An unreadable lock, an
# unknown branch inventory or a missing package must keep its own status.
def resolve($snapshots):
  . as $column
  | (first(.candidates[] | $snapshots[.] | select(.status != "missing_branch"))
     // $snapshots[$column.branch]);

def cell($name):
  (if .status == "invalid" or .status == "truncated" then .status = "unknown" else . end) |
  {branch, status} +
  (if .status != "ok" then {}
   elif .packages[$name] == null then {status: "missing_package"}
   else .packages[$name] | {version, composer_section} end);

# Count each project once per package. A positive finding remains valid even
# if a different branch failed. Absence needs evidence from every relevant ref.
def result($resolved; $name):
  if any($resolved[]; .resolved.packages[$name] != null) then "present"
  elif any($resolved[]; .resolved.status == "ok")
    and all($resolved[]; .resolved.status == "ok" or (.optional and .resolved.status == "missing_branch"))
  then "absent"
  else "unknown" end;

def matrix($cols; $names; $verify):
  . as $project
  | INDEX(.snapshots[]; .slot) as $snapshots
  | INDEX($cols[]; .branch) as $labels
  | ($cols | map(. + {resolved: resolve($snapshots)})) as $resolved
  | $names[] as $name
  | {source: $project.source, package: $name, result: result($resolved; $name), stages: (
      $resolved | map(
        . as $column
        | .resolved | (cell($name) +
          (if .slot == $column.branch then {} else {same_as: $labels[.slot].label} end))
        | {key: $column.label, value: .}
      ) | from_entries
      | if $verify then
          .PROD = (if $project.prod.reason == "confirmed" then {status:"ok", same_as:$cols[-1].label}
                   else {status:"unknown", reason:$project.prod.reason} end)
        else . end
    )};
