include "lock";
include "branches";

def read_lock($branch; $alias):
  .data.project.repository[$alias].nodes as $files
  | if any(.errors[]?; .path[2] == $alias) or ($files | type) != "array" then
      {status: "unknown"}
    elif ($names | index($branch)) == null then
      if $files == [] then {status: "missing_branch"} else {status: "unknown"} end
    elif $files == [] then {status: "missing_lock"}
    elif $cache then
      ($files[0].rawSize | try tonumber catch null) as $size
      | if ($files | length) == 1 and ($files[0].oid | type == "string" and test("^[0-9a-f]{40}([0-9a-f]{24})?$"))
           and ($size | type == "number" and . >= 0 and . == floor)
        then {status:"pending", oid:$files[0].oid, size:$size} else {status:"unknown"} end
    elif ($files | length) != 1 or ($files[0].rawBlob | type) != "string" then
      {status: "unknown"}
    elif (try ($files[0].rawSize | tonumber) catch null) != ($files[0].rawBlob | utf8bytelength) then
      {status: "truncated"}
    elif $profile then {status:"raw",alias:$alias,size:($files[0].rawSize|tonumber)}
    else
      try ($files[0].rawBlob | fromjson | [lock_packages($packages)]
        | {status: "ok", packages: INDEX(.[]; .package)})
      catch {status: "invalid"}
    end;

($columns[0] | requested_branches) as $refs
| $columns[0][] as $column
| ($column | select_branch($names)) as $branch
| {slot: $column.branch, branch: $branch, optional: $column.optional, packages: {},
   sha: (if $branch == $columns[0][-1].branch and (.data.project.repository | has("prodHead"))
         then .data.project.repository.prodHead.sha
         else .data.project.repository["head\($refs | index($branch))"].sha end)}
  + read_lock($branch; "lock\($refs | index($branch))")
| if .status == "pending" and (.sha | type == "string" and test("^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$") | not)
  then .status = "unknown" else . end
