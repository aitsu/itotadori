include "prod-fixture";
include "ref-history";

# Each alias represents the same branch data served by the REST mock.
def blob($text):
  {nodes: [{rawBlob: $text, rawSize: ($text | utf8bytelength | tostring),
    oid:(if $text == $main then "6d547bcadbd99f375a52b7ec11c574014943a570"
         elif $text == $dev then "af0ca67e8e9792e9ed297a4041682897f7917629"
         else "d578cd6bb9951359bcff4b35c25bf068f8c58cce" end)}]};

def project($path):
  ($path == "bereich/team/sub/tiefer/alpha") as $ci
  | (if $ci then $main elif $path == "bereich/team/zeta" then $dev else $main end) as $base
  | (if $scenario == "master-only" or ($scenario == "mixed-main" and $path == "bereich/team/zeta")
     then ["master"]
     elif $scenario == "no-base" then []
     elif $scenario == "both-main" or $scenario == "main-denied" or $scenario == "main-no-lock"
     then ["master","main"]
     else ["main"] end) as $primary
  | {fullPath: $path, repository: {
      empty: false,
      branchCount: (($primary | length) + (if $ci then 3 else 2 end)),
      branchNames: ($primary + ["test","ref"] + (if $ci and $scenario != "more-branches" then ["ci"] else [] end)),
      lock0: (if ($primary | index("main")) and $scenario != "main-no-lock"
              then blob(if $scenario == "cache-change" then $test else $base end) else {nodes: []} end),
      lock1: (if $ci then blob($dev) else {nodes: []} end),
      lock2: (if $ci then blob($test) else blob($base) end),
      lock3: blob($base),
      lock4: (if $primary | index("master") then blob($main) else {nodes: []} end)
    }};

# Answer only the fields requested for each immutable commit. A wrong SHA
# cannot be served by a branch fallback in this fixture.
def pinned_blobs($query; $path):
  [$query | match("lock([0-9]+): blobs\\(paths: \\[\"composer.lock\"\\], ref: \"([a-f0-9]{40})\", first: 1\\)";"g")
    | (.captures | map(.string)) as [$index,$sha]
    | {key:("lock"+$index),value:(
        if $scenario=="shared-missing" and $sha==shared_sha("a") then {nodes:[]}
        elif $sha | test("^[abc]") then blob(shared_lock($sha)|tojson)
          | .nodes[0].oid = ({"a": "d43a3702322edb35f70b0e5d8817e79a01c8fecb", "b": "37b1f20906005f5d6a0b7161345b8d533c1c3c1d", "c": "8467b92c40edbef25ba50d193f65e2fddb76fcf3"}[$sha[0:1]])
        elif $scenario=="history-page" or $scenario=="group-builders" then
          if $sha==("0"*39 + "2") then blob($dev)
          elif $sha==("0"*39 + "3") then blob($test)
          else error("unrecognized pinned SHA") end
        else project($path).repository["lock"+({"1":"0","2":"1","3":"2","4":"3","6":"4"}[$sha[-1:]])] end
        | if $query | contains("rawBlob") then . else del(.nodes[]?.rawBlob) end)}] | from_entries;

{currentUser: {id: "gid://gitlab/User/1"}} as $user
| if .query | startswith("query ItotadoriAccess") then {data: $user}
  elif $scenario == "view-no-job-fields" and (.query | test("jobs\\(first: 100")) then
    {errors:[{extensions:{code:"undefinedField",fieldName:"refName"}}]}
  elif ($scenario|startswith("shared-long")) and (.query|test("^query Itotadori(Ref|Job)History")) then release_fixture($user; $scenario)
  elif .query | test("^query Itotadori(Job|Deployment)History") then graphql_history($user; $scenario)
  elif $scenario == "no-schema" then
    {errors: [{message:"Unknown field", extensions:{code:"undefinedField"}}]}
  elif .query | startswith("query ItotadoriGroup") then
    (if .variables.after == null then
       {nodes: [{fullPath:"bereich/team/zeta"},{fullPath:"external/shared"}],
        pageInfo:{hasNextPage:true,endCursor:"another-page"}}
     elif .variables.after == "another-page" then
       {nodes:[{fullPath:"bereich/team/sub/tiefer/alpha"}],pageInfo:{hasNextPage:false,endCursor:null}}
     else error("unexpected group cursor") end) as $projects
    | {data: ($user + {group:{fullPath:"bereich/team", projects:$projects}})}
  elif .query | startswith("query ItotadoriHeads") then
    .variables.path as $path | .query as $q | project($path).repository as $repo
    | (if $q | contains("jobs(first: 100)") then graphql_history($user; $scenario).data.project else {} end) as $jobs
    | [$q | match("head([0-9]+): commit\\(ref: \"refs/heads/([^\"]+)\"\\)"; "g")
       | (.captures | map(.string)) as [$index,$branch]
       | {key:("head"+$index), value:(
          if $repo.branchNames | index($branch) then {sha:("0"*39+{main:"1",ci:"2",test:"3",ref:"4",master:"6"}[$branch])}
          else null end)}] | from_entries as $heads
    | {data:($user + {project:($jobs + {fullPath:$path,id:("gid://gitlab/Project/"+(if $path|endswith("/alpha") then "21" else "8" end)),
        repository:($heads + ($repo|{empty,branchCount,branchNames}))})})}
    | if $scenario=="view-job-denied" then .data.project.jobs=null |
        .errors=[{path:["project","jobs"],message:"forbidden"}] else . end
  elif .query | startswith("query ItotadoriLockBatch") then
    {data:($user + {project:{fullPath:.variables.path,repository:pinned_blobs(.query;.variables.path)}})}
    | if $scenario=="view-denied" then
        .errors=[{path:["project","repository","lock0"],message:"forbidden"}] | .data.project.repository.lock0=null
      else . end
  elif .query | startswith("query ItotadoriBranches") then
    if .variables.offset != 3 then error("wrong branch offset")
    else {data: ($user + {project:{repository:{branchNames:["ci"]}}})} end
  elif .query | startswith("query ItotadoriFindProject") then
    if .query | test("blobs\\(|rawBlob|prod:|pipeline") then error("unexpected content or deployment query")
    elif .variables.path == "bereich/team/gesperrt" then {data:($user + {project:null})}
    else project(.variables.path) as $p
      | [.query | match("head([0-9]+): commit\\(ref: \"refs/heads/([^\"]+)\"\\)"; "g")
          | (.captures | map(.string)) as [$index,$branch]
          | {key:("head"+$index),value:{sha:("0"*39 + ({main:"1",ci:"2",test:"3",
              ref:(if $scenario == "find-shared" or ($scenario | startswith("grep-")) then "1" else "4" end),master:"6"}[$branch] // "5"))}}]
      | from_entries as $heads
      | {data:($user + {project:{fullPath:$p.fullPath,repository:($p.repository | {empty,branchCount,branchNames} + $heads)}})}
      | .data.project.id = (if $p.fullPath == "bereich/team/zeta" then "gid://gitlab/Project/8" else "gid://gitlab/Project/21" end)
      | if $scenario == "find-empty" then .data.project.repository.empty = true
        elif $scenario == "find-head-denied" then
          .errors = [{path:["project","repository","head0","sha"],message:"denied"}]
          | .data.project.repository.head0.sha = null
        elif $scenario == "missing-ref" then
          .data.project.repository |= (.branchNames -= ["ref"] | .branchCount -= 1)
        else . end
    end
  elif .query | startswith("query ItotadoriFindTree") then
    .variables as $v
    | if (.query | contains("recursive: true") and contains("paginatedTree(ref: $sha") and
             contains("after: $after") and contains("nodes { path }") and (test("rawBlob|rawText|content") | not)) == false
           or ($v.sha | test("^[0-9a-f]{40}$") | not) then error("wrong tree request")
      elif $scenario == "find-old" then {errors:[{extensions:{code:"undefinedField"}}]}
      elif $scenario == "find-denied" and ($v.sha | endswith("3")) and $v.after != null then
        {errors:[{path:["project","repository","paginatedTree"],message:"access denied"}],data:$user}
      else ((if $scenario | startswith("grep-") then $grep_files[0]
            | map(select((.path | endswith("test-only.twig") | not) or ($v.sha | endswith("3"))))
          elif $v.directory == "" and ($v.sha | endswith("3")) then $tree[0] + [{type:"blob",path:"test-only.woff2"}]
          else $tree[0] end)
        | map(select($v.directory == "" or (.path | startswith($v.directory + "/"))))) as $entries
        | (if $v.after == null then 0 else ($v.after | ltrimstr("page-") | tonumber) end) as $offset
        | {data:($user + {project:{repository:{paginatedTree:{
            nodes:[{blobs:{nodes:[$entries[$offset:($offset+5)][] | select(.type == "blob") | {path}],
                          pageInfo:{hasNextPage:false}}}],
            pageInfo:{hasNextPage:($entries|length > $offset+5),endCursor:("page-"+(($offset+5)|tostring))}
          }}}})}
        | if $scenario == "find-bad-page" and ($v.sha | endswith("3")) and $offset == 5 then
            .data.project.repository.paginatedTree.nodes[0].blobs.nodes = null
          elif $scenario == "find-cycle" then
            .data.project.repository.paginatedTree.pageInfo = {hasNextPage:true,endCursor:"page-5"}
          else . end
      end
  elif .query | startswith("query ItotadoriGrepBlobs") then
    .variables as $v | (.query | contains("rawTextBlob")) as $content
    | if ($v.sha | test("^[0-9a-f]{40}$") | not) or ($v.paths | length) > 50
          or ($content and ($v.paths | length) != 1) then error("unexpected blob request")
      elif $scenario == "grep-old" or ($scenario == "grep-old-content" and $content)
        then {errors:[{extensions:{code:"undefinedField"}}]}
      else [$grep_files[0][] | select(.path as $p | $v.paths | index($p))
        | {path,oid,size:(if $scenario == "grep-bad-size" and (.path | endswith(".twig")) then {} else (.size | tostring) end)} + (if $content then {rawTextBlob:(
            if .binary then null elif $scenario == "grep-truncated" and (.path | endswith(".twig")) then .text + "x"
            else .text end)} else {} end)] as $nodes
        | {data:($user + {project:{fullPath:$v.project,repository:{grepBlobs:{nodes:$nodes}}}})}
        | if $scenario == "grep-denied" and any($nodes[]; .path | endswith("copy.scss")) then
            .errors = [($nodes | to_entries[] | select(.value.path | endswith("copy.scss"))) as $node
              | {path:["project","repository","grepBlobs","nodes",$node.key,"oid"],message:"access denied"}]
          else . end
      end
  elif .query | startswith("query ItotadoriStageLock") then
    if $scenario | startswith("shared-") then
      if (.query | contains("blobs(paths: [\"composer.lock\"], ref: $sha, first: 1)") | not)
        then error("stage must query composer.lock at its supplied SHA") else . end
      | .variables.sha as $sha
      | {data:($user + {project:{fullPath:.variables.path,repository:{blobs:(
          if $scenario == "shared-missing" and $sha == shared_sha("a") then {nodes:[]}
          else blob(shared_lock($sha) | tojson) end)}}})}
    elif .variables.sha != ("0"*39 + "2") then error("stage must read the deployed SHA") else
      {data:($user + {project:{fullPath:.variables.path,repository:{blobs:blob($dev)}}})} end
  elif ($scenario == "view-raw-limit" or $scenario == "view-raw-complexity") and
       (.query | startswith("query ItotadoriBlobs") and contains("lock1:")) then
    {errors:[{message:(if $scenario == "view-raw-limit" then "Size limit exceeded" else "Query complexity exceeded" end)}]}
  elif .query | startswith("query ItotadoriBlobs") then
    .variables.path as $path
    | pinned_blobs(.query; $path)
    | if $scenario=="view-duplicate" and length != 1 then error("duplicate payload") else . end
    | if $scenario == "cache-mismatch" then .lock0.nodes[0].rawBlob |= gsub("6";"7") else . end
    | {data:($user + {project:{fullPath:$path,repository:.}})}
  elif .query | startswith("query ItotadoriProject") then
    if $scenario == "history-page" and (.query | contains("lock2:") | not) then
      .variables.path as $path | (.query | contains("ref: \"ci\"")) as $ci_requested
      | ($path | endswith("/alpha")) as $ci_exists
      | {data:($user + {project:{fullPath:$path,repository:{
          branchCount:(if $ci_exists then 2 else 1 end),branchNames:(if $ci_exists then ["ci","test"] else ["test"] end),empty:false,
          lock0:(if $ci_requested then (if $ci_exists then blob($dev) else {nodes:[]} end) else blob($test) end),
          head0:(if $ci_requested and ($ci_exists | not) then null else {sha:("0"*39+(if $ci_requested then "2" else "3" end))} end),
          lock1:blob($test),head1:{sha:("0"*39+"3")}
      }}})}
    elif $scenario == "release-profile" then
      .query as $query | .variables.path as $path
      | if all($release_branches[0] | to_entries[]; . as $branch
               | $query | contains("lock\($branch.key): blobs(paths: [\"composer.lock\"], ref: \"\($branch.value.name)\""))
        then project($path)
        else error("unexpected release profile branch query") end
      | .repository.branchNames = [$release_branches[0][].name | select(. != "develop" or ($path | endswith("/alpha")))]
      | .repository.branchCount = (.repository.branchNames | length)
      | {data:($user + {project:.})} | graphql_prod($query; $scenario)
    elif ($scenario == "custom" or $scenario == "prod-branch") and (.query | contains("ref: \"release/next\"") and (contains("lock1:") | not)) then
      .query as $query | {data: ($user + {project:{fullPath:.variables.path,repository:{
        empty:false, branchCount:1, branchNames:["release/next"], lock0:blob($dev)
      }}})} | graphql_prod($query; $scenario)
    elif (.query | contains("refType: HEADS") and contains("lock0: blobs(paths: [\"composer.lock\"], ref: \"main\"")
          and contains("lock4: blobs(paths: [\"composer.lock\"], ref: \"master\"") and (contains("lock5:") | not)) | not
      then error("incomplete query")
    elif $scenario == "cache-old" and (.query | contains("oid rawSize")) then
      {errors:[{extensions:{code:"undefinedField",fieldName:"oid"}}]}
    elif .variables.path == "bereich/team/gesperrt" then {data: ($user + {project:null})}
    else .query as $query
      | {data: ($user + {project: project(.variables.path)})}
      | .data.project.id = "gid://gitlab/Project/8"
      | if $query | contains("head0: commit") then
          .data.project.repository |= (. + {
            head0:{sha:("0"*39+"1")},head1:{sha:("0"*39+"2")},head2:{sha:("0"*39+"3")},
            head3:{sha:("0"*39+"4")},head4:{sha:("0"*39+"6")}})
        else . end
      | if $query | contains("oid rawSize") then
          .data.project.repository |= with_entries(if .key | startswith("lock") then del(.value.nodes[]?.rawBlob) else . end)
        else . end
      | graphql_prod($query; $scenario)
      | if $scenario == "truncated" and .data.project.fullPath == "bereich/team/sub/tiefer/alpha"
          then .data.project.repository.lock0.nodes[0].rawSize = "30000000"
        elif $scenario == "main-denied" then
          .errors = [{path:["project","repository","lock0"], message:"access denied"}]
          | .data.project.repository.lock0 = null
        elif $scenario == "missing-lock" then .data.project.repository.lock1.nodes = []
        elif $scenario == "invalid-lock" then .data.project.repository.lock1 = blob("{")
        elif $scenario == "partial-graphql" or ($scenario == "ci-denied" and .data.project.fullPath == "bereich/team/sub/tiefer/alpha") then
          .errors = [{path:["project","repository","lock1"], message:"access denied"}]
          | .data.project.repository.lock1 = null
        else . end
    end
  else error("unexpected query") end
