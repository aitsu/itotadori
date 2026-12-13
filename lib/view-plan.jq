include "catalog";
def csv_names:
  if . == "" then [] else split(",") | map(gsub("^\\s+|\\s+$";"")) | branch_list(null) end;
($catalog[0] // {}) as $c
| ($branches | csv_names) as $base
| ($branch_filter | csv_names) as $bf
| ($stage_filter | csv_names) as $sf
| ($optional | csv_names) as $opt
| def plan:
    (.branches // $base) as $names
    | (.stages // $c.stages // {}) as $stages
    | {branches:(if $view == "stages" then [] else
          [$names[] as $b | select(($bf == []) or ($bf | index($b)))
           | {branch:$b,label:$b,kind:"Branch",candidates:[$b],optional:($opt | index($b) != null)}
             + (({main:"master",MAIN:"MASTER"}[$b]) as $alt
                | if $alt and ($names | index($alt) == null) then {alternate:$alt} else {} end)] end),
       stages:(if $view == "branches" then [] else
          [(if $sf == [] then $stages | keys_unsorted else $sf end)[] as $name
           | {name:$name} + ($stages[$name] // {})] end)};
{default:({} | plan), projects:($c.projects // [] | map({key:.path,value:(.scan_plan // {} | plan)}) | from_entries)}
