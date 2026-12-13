include "locale";
include "evidence";
include "format";
include "projects";

def display:
  if .reason then .reason | prod_label
  elif .status == "unknown" then $ENV.ITO_UNKNOWN
  elif .status == "missing_branch" then $ENV.ITO_BRANCH_MISSING
  elif .status == "missing_lock" then $ENV.ITO_LOCKFILE_MISSING
  elif .status == "missing_package" then "n/a"
  elif .same_as then format_stage(.same_as)
  else .version end;

def mark:
  if .constraint_status == "match" then $ENV.ITO_MATCH
  elif .constraint_status == "no_match" then $ENV.ITO_OUTSIDE_RANGE
  elif .constraint_status == "unknown" and .version != null then $ENV.ITO_UNAVAILABLE_DETAIL
  else "" end;

def rows($cols; $filtered):
  (if $filtered then [$ENV.ITO_CONSTRAINT] else [] end) as $header |
  if $cols == [] then
    [$ENV.ITO_SOURCE, $ENV.ITO_PACKAGE, $header[], $ENV.ITO_LOCKED_VERSION],
    (.[] | [.source, .package, (if $filtered then .constraint // "–" else empty end),
      ((if .status == "unknown" then $ENV.ITO_UNKNOWN else .version // "n/a" end) + mark)])
  else
    [$ENV.ITO_PROJECT, $ENV.ITO_PACKAGE, $header[], ($cols[] | .label + " " + .kind), (if $verify then "PROD Stage" else empty end),
      (if $with_info then project_headers else empty end)],
    (.[] | . as $row | [.source, .package, (if $filtered then .constraint // "–" else empty end),
      ($cols[] | $row.stages[.label] | display + mark),
      (if $verify then .stages.PROD | display + mark else empty end),
      (if $with_info then .project_info | project_cells else empty end)])
  end;

.filtered as $filtered | [.rows | rows($columns[0]; $filtered)]
| if $layout == "csv" then "\uFEFF", (.[] | excel_csv_row, "\r\n")
  else (aligned_table | ., "\n") end
