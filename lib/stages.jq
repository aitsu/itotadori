# Branch names are case-sensitive. The first candidate determines column order.
def names:
  split(",") | map(gsub("^\\s+|\\s+$"; ""));

def validate($condition; $message):
  if $condition then . else error($message) end;

($branches | names) as $ordered
| validate(($ordered | length > 0 and length == (unique | length)
              and all(.[]; length > 0 and (test("[[:space:][:cntrl:]]") | not)));
           $ENV.ITO_INVALID_BRANCH_NAMES)
| (if $has_optional == "" then $ordered | map(select(. == "ci"))
   else $optional | names end) as $optional_names
| validate(($optional_names - $ordered | length == 0);
           $ENV.ITO_ITOTADORI_OPTIONAL_BRANCHES_CONTAINS_AN_UNKNOWN_BRANCH)
| ($mappings | split("\n") | map(select(length > 0) | capture("^(?<key>[^=]+)=(?<value>.*)$"))
   | from_entries) as $file
| ($ENV | with_entries(select(.key | test("^ITOTADORI_STAGE_[A-Z][A-Z0-9_]*$")))) as $environment
| (if $tree_search then {} else $file + $environment end | to_entries | map({
    label: (.key | ltrimstr("ITOTADORI_STAGE_")), candidates: (.value | names)
  })) as $stages
| validate(($stages | all(.[];
    (.candidates | length > 0 and length == (unique | length)) and
    (.candidates - $ordered | length == 0) and
    (.candidates[:-1] - $optional_names | length == 0)));
    $ENV.ITO_STAGE_FALLBACK_INVALID)
| validate(($stages | map(.candidates[0]) | length == (unique | length));
           $ENV.ITO_EACH_BRANCH_CAN_HAVE_ONLY_ONE_STAGE_COLUMN)
| ($stages | INDEX(.[]; .candidates[0])) as $by_branch
| $ordered | map(
    . as $branch
    | ($by_branch[$branch] // {
        label: ascii_upcase,
        candidates: (if $branch == "ci" and ($optional_names | index("ci")) and ($ordered | index("main"))
                     then ["ci", "main"] else [$branch] end)
      })
    | . + {branch: $branch, optional: ($optional_names | index($branch) != null),
           kind: (if $by_branch[$branch] or (["ci","test","ref"] | index($branch))
                  then "Stage" else "Branch" end)}
    # Keep explicitly configured main and master columns independent.
    | ({main: "master", MAIN: "MASTER"}[$branch]) as $alternate
    | if $alternate and ($ordered | index($alternate) == null)
      then . + {alternate: $alternate} else . end
  )
| validate(($tree_search or (map(.label) | length == (unique | length))); $ENV.ITO_DUPLICATE_COLUMN_NAMES_IN_THE_MATRIX)
