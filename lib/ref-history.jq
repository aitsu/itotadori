include "evidence";

# The outer connection covers all pipelines for one ref. Overflowing job
# connections continue independently at their own pipeline IID and cursor.
def history_request($path; $ref; $source; $iid; $after):
  {path:$path,after:(if $after == "" then null else $after end)} as $vars
  | "pageInfo { hasNextPage endCursor }" as $info
  | "nodes { id name status refName createdByTag finishedAt }" as $jobs
  | if $iid == "" then
      {variables:($vars + {ref:$ref,source:(if $source == "" then null else $source end)}),
       query:("query ItotadoriRefHistory($path: ID!, $after: String, $ref: String!, $source: String) {
         currentUser { id } metadata { version } project(fullPath: $path) { fullPath
           pipelines(first: 8, after: $after, ref: $ref, source: $source) { " + $info + "
             nodes { iid ref sha jobs(first: 12, jobKind: BUILD) { " + $jobs + " " + $info + " } }
           } } }")}
    else
      {variables:($vars + {iid:$iid}),
       query:("query ItotadoriRefHistory($path: ID!, $after: String, $iid: ID!) {
         currentUser { id } project(fullPath: $path) { fullPath pipeline(iid: $iid) {
           iid ref sha jobs(first: 100, after: $after, jobKind: BUILD) { " + $jobs + " " + $info + " }
         } } }")}
    end;

def next_cursor:
  if .hasNextPage == false then ""
  elif .hasNextPage == true and (.endCursor | type == "string" and length > 0 and (test("[[:cntrl:]]")|not)) then .endCursor
  else error("invalid page") end;

def history_page($path; $ref; $iid):
  select(.data.project.fullPath == $path)
  | (if $iid == "" then
       select((.data.metadata.version | split(".")[0] | tonumber) >= 17)
       | .data.project.pipelines | {nodes, next:(.pageInfo | next_cursor)}
     else .data.project.pipeline | select(.iid == $iid) | {nodes:[.], next:""} end)
  | select(.nodes | type=="array" and all(.[];
        .ref == $ref and (.iid|type=="string" and test("^[1-9][0-9]*$"))
        and (.sha | sha)
        and (.jobs.nodes|type=="array" and all(.[];
             (.name|type=="string") and (.status|type=="string") and .refName==$ref
             and (.createdByTag|type=="boolean")))))
  | {next, overflow:[.nodes[] | (.jobs.pageInfo | next_cursor) as $n | select($n != "") | [.iid,$n]],
     data:{project:{jobs:{nodes:[.nodes[] | .sha as $sha | .jobs.nodes[] | select(.status != "CREATED")
       | . + {pipeline:{commit:{sha:$sha}}}]}}}};
