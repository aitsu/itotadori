include "branches";
include "evidence";

# Alias names are generated locally. Escape every configured string as a
# GraphQL string literal; only the project path is a query variable.
(if $cache then "oid rawSize" else "rawBlob rawSize" end) as $fields
| ($columns[0] | requested_branches | to_entries | map(
  "lock\(.key): blobs(paths: [\"composer.lock\"], ref: \(.value | @json), refType: HEADS, first: 1) { nodes { \($fields) } }"
) | join(" ")) as $locks
| $columns[0][-1].branch as $ref
| (if $detail or $cache or $tree_search then $columns[0] | requested_branches | to_entries
     | map(select(($verify and .value == $ref) | not))
     | map("head\(.key): commit(ref: \(("refs/heads/" + .value) | @json)) { sha }") | join(" ")
   else "" end) as $heads
| (if $detail then "id startedAt finishedAt" else "" end) as $job_detail
| (if $detail then "id status createdAt" else "" end) as $pipeline_detail
| (if $detail then "iid createdAt finishedAt" else "" end) as $deployment_detail
| (if $detail then "pipeline { id }" else "" end) as $job_pipeline
| (if $verify then "prodHead: commit(ref: \(("refs/heads/" + $ref) | @json)) { sha }" else "" end) as $head
| (if $verify == false then ""
   elif $environment != "" then
     "prod: environment(name: \($environment | @json)) { name deployments(first: 1, orderBy: {createdAt: DESC}) { nodes { ref sha status tag \($deployment_detail) job { name status \($job_detail) \($job_pipeline) } } } }"
   else
     ($jobs | to_entries | map(
       (if .key == 0 then "" else (.key | job_field) + ": " end)
       + "job(name: \(.value | @json)) { name status createdByTag \($job_detail) }"
     ) | join(" ")) as $fields
     | "prod: pipelines(ref: \($ref | @json), refType: HEADS, first: 1) { nodes { ref sha \($pipeline_detail) \($fields) } }"
   end) as $prod
| ($ARGS.named.pinned // false) as $pinned
| (if $pinned then "ItotadoriHeads" elif $tree_search then "ItotadoriFindProject" else "ItotadoriProject" end) as $operation
| {query: ("query " + $operation + "($path: ID!) { currentUser { id } project(fullPath: $path) { id fullPath repository { empty branchCount branchNames(searchPattern: \"*\", offset: 0, limit: 100) "
    + (if $tree_search or $pinned then $heads else $locks + " " + $heads + " " + $head end) + " } " + $prod + " " + ($ARGS.named.job_fields // "") + " } }"),
   variables: {path: $path}}
