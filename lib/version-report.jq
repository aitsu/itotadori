include "locale";
include "composer-version";

def version_cell($rule):
  .constraint_status = (
    if .status == "missing_package" or .status == "missing_branch" then "absent"
    elif .version == null then "unknown"
    else try (if .version | cv_satisfies($rule.groups) then "match" else "no_match" end) catch "unknown" end);

def apply_rule($rule; $verify):
  if $rule == null then . else
    .constraint = $rule.text
    | if .stages == null then version_cell($rule)
      else
        .stages = (.stages | with_entries(
          if $verify and .key == "PROD" then . else .value = (.value | version_cell($rule)) end))
        | [.stages[] | .constraint_status // empty] as $states
        | .constraint_status = (
            if $states | index("match") then "match"
            elif $states | index("unknown") then "unknown"
            elif $states | index("no_match") then "no_match"
            elif .result == "absent" then "absent" else "unknown" end)
        | if $verify then .stages.PROD.constraint_status =
            (if .stages.PROD.same_as then .stages[.stages.PROD.same_as].constraint_status else "unknown" end)
          else . end
      end
  end;

def row_matches:
  if has("constraint_status") then .constraint_status == "match" else .result == "present" end;

def version_statistics:
  map(select(has("constraint_status"))) | group_by(.package)[] |
  localized($ENV.ITO_VERSION_FILTER_MATCHES; [(.[0].package), (.[0].constraint), (map(select(.constraint_status == "match"))|length)]) +
  localized($ENV.ITO_OUTSIDE_RANGE_DETAIL; [(map(select(.constraint_status == "no_match"))|length)]) +
  localized($ENV.ITO_ABSENT; [(map(select(.constraint_status == "absent"))|length)]) +
  localized($ENV.ITO_UNKNOWN_DETAIL; [(map(select(.constraint_status == "unknown"))|length)]);
