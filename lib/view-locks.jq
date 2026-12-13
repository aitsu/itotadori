include "lock";
# Alias order matches the private list of distinct project commits for this batch.
. as $body
| $shas | to_entries[]
| .value as $sha | ("lock" + (.key | tostring)) as $alias
| $body.data.project.repository[$alias].nodes as $nodes
| {sha:$sha, packages:{}, status:"unknown"} + (
    if $body.data.project.fullPath != $project or any($body.errors[]?; .path[2] == $alias) then {}
    elif $nodes == [] then {status:"missing_lock"}
    elif ($nodes | type != "array" or length != 1) then {}
    else $nodes[0] as $node | ($node.rawSize | try tonumber catch null) as $size
      | if ($size | type != "number" or . < 0 or . != floor) then {}
        elif $metadata then
          if ($node.oid | type == "string" and test("^[0-9a-f]{40}([0-9a-f]{24})?$")) then
            {oid:$node.oid, size:$size, status:"pending"}
          else {} end
        elif ($node.rawBlob | type != "string") or ($node.rawBlob | utf8bytelength) != $size then {status:"truncated"}
        elif $profile or $size >= 1048576 then {status:"raw",alias:$alias,size:$size}
        else try ($node.rawBlob | fromjson | [lock_packages($packages)] | {status:"ok",packages:INDEX(.[]; .package)})
             catch {status:"invalid"} end
    end)
