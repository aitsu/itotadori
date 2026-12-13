include "prod-fixture";

# The old release pipeline contains a manual deployment finished after the rename.
def release_job($id; $name; $date):
  {id:("gid://gitlab/Ci::Build/"+($id|tostring)), name:$name, refName:"ref",
   createdByTag:false,status:"SUCCESS",finishedAt:($date+"T09:00:00Z")};

def release_fixture($user; $scenario):
  .variables as $v | .query as $q
  | release_job(21;"ship-old";"2026-03-02") as $old
  | release_job(47;"ship-new";"2026-03-01") as $new
  | [$new, ($new + {id:"49",status:"MANUAL",finishedAt:null}),
     ($new + {id:"48",status:"FAILED",finishedAt:"2026-03-03T09:00:00Z"}),
     ($new + {id:"50",name:"ship-new-preview",finishedAt:"2026-03-04T09:00:00Z"})] as $attempts
  | {hasNextPage:false,endCursor:null} as $end
  | {iid:"3",sha:shared_sha("c"),ref:"ref",jobs:{nodes:$attempts,pageInfo:$end}} as $recent
  | {iid:"1",sha:shared_sha("a"),ref:"ref",jobs:{nodes:[$old],pageInfo:$end}} as $past
  | (if $q | startswith("query ItotadoriJobHistory") then
      (($v.after // "1")|tonumber) as $page
      | {jobs:{nodes:(
          [range(0; (if $page==12 then 0 elif $page==1 then 96 else 100 end)) as $i |
           $new + {name:"compile",refName:"main",id:(10000-$page*100-$i|tostring)}]
          + (if $page==1 then ($attempts|map(.+{pipeline:{id:"3",commit:{sha:$recent.sha}}}))
             elif $page==12 then [$old+{pipeline:{id:"1",commit:{sha:$past.sha}}}] else [] end)),
          pageInfo:{hasNextPage:($page<12),endCursor:($page+1|tostring)}}}
    elif ($q | contains("jobKind: BUILD") | not) or ($q | test("updatedAfter|refType|retried: false")) then
      error("incomplete build history query")
    elif $scenario=="shared-long-error" and $v.iid=="1" then null
    elif $v.iid=="1" and $v.after=="older-attempts" then {pipeline:$past}
    elif $v.ref!="ref" then error("unexpected ref")
    elif $v.source=="parent_pipeline" then
      {pipelines:{nodes:[$past | .jobs={nodes:[range(12) as $i | $old+{id:(100+$i|tostring),name:"unit-tests"}],pageInfo:{hasNextPage:true,endCursor:"older-attempts"}}],pageInfo:$end}}
    elif $v.after=="more-pipelines" then {pipelines:{nodes:[],pageInfo:$end}}
    elif $v.after==null and $v.source==null then
      {pipelines:{nodes:[$recent],pageInfo:{hasNextPage:true,endCursor:"more-pipelines"}}}
    else error("unexpected history cursor") end) as $result
  | if $result==null then {errors:[{message:"forbidden"}]}
    else {data:($user+{metadata:{version:(if $scenario=="shared-long-legacy" then "16.11.0" else "17.9.0" end)},project:($result+{fullPath:$v.path})})} end;
