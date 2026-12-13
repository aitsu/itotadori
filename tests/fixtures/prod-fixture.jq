# Commits a, b and c belong to progressively newer pipelines on the same ref.
def shared_sha($rev): $rev + ({"a":"1","b":"2","c":"3"}[$rev] * 39);

def shared_lock($sha):
  ({"a":"6.3.1","b":"6.3.2","c":"6.3.3"} | to_entries[]
   | select(shared_sha(.key) == $sha) | .value) as $version
  | {packages:[{name:"drupal/webform", type:"drupal-module", version:$version}], "packages-dev":[]};

def shared_job($id; $rev; $stage; $status; $finished):
  {id:$id, name:("deploy-example-" + $stage), ref:"ref", tag:false, status:$status,
   finished_at:$finished, commit:{id:shared_sha($rev)},
   pipeline:{id:{"a":1,"b":2,"c":3}[$rev], ref:"ref", sha:shared_sha($rev)}};

def shared_jobs($scenario; $page):
  "2026-01-02T09:00:00Z" as $early | "2026-01-03T09:00:00Z" as $later
  | if $page == 1 then [
      (shared_job(99;"c";"prod";"success";$later) | .ref = "other" | .pipeline.ref = .ref),
      (shared_job(98;"c";"prod";"success";$later) | .tag = true),
      (if $scenario == "shared-migration" then
         (shared_job(44;"c";"ci";"success";$later) | .ref = "ci" | .pipeline.ref = .ref),
         (shared_job(43;"b";"ci";"success";$early) | .ref = "main" | .pipeline.ref = .ref),
         (shared_job(42;"b";"prod";"success";$later) | .ref = "main" | .pipeline.ref = .ref)
       else empty end),
      shared_job(33;"c";"ref";"success";$later),
      shared_job(32;"c";"prod";"manual";null),
      shared_job(31;"c";"qa";"manual";null),
      (if $scenario == "shared-retry" then
         shared_job(30;"c";"prod";"failed";$later), shared_job(29;"c";"prod";"running";null),
         shared_job(28;"c";"prod";"canceled";$later), shared_job(27;"c";"prod";"skipped";null),
         shared_job(26;"b";"prod";"success";"2026-01-03T08:30:00Z")
       else empty end),
      shared_job(24;"b";"ref";"success";$early),
      shared_job(23;"b";"prod";"manual";null)
    ]
    else [
      # A retry in pipeline a finishes after the successful deployment from b.
      (if $scenario == "shared-retry" then shared_job(22;"a";"prod";"success";"2026-01-03T10:00:00+01:00") else empty end),
      shared_job(14;"a";"ref";"success";"2026-01-01T10:00:00Z"),
      shared_job(13;"a";"prod";"success";"2026-01-01T11:00:00Z")
    ] end;

# Synthetic job and deployment data shared by the REST and GraphQL fixtures.
def evidence($scenario):
  ("0" * 39 + "4") as $head
  | {head:$head, sha:$head, ref:"ref", tag:false, job:"build-deploy-prod",
     status:"success", deployment:"success", environment:"production"}
  | if $scenario == "prod-stale" then .sha = ("0" * 39 + "2")
    elif $scenario == "prod-manual" then .status = "manual"
    elif $scenario == "prod-failed" or $scenario == "history-page" then .status = "failed"
    elif $scenario == "prod-deploy-failed" then .deployment = "failed"
    elif $scenario == "prod-running" then .status = "running"
    elif $scenario == "prod-pending" then .status = "pending"
    elif $scenario == "prod-canceled" then .status = "canceled"
    elif $scenario == "prod-skipped" then .status = "skipped"
    elif $scenario == "prod-wrong-job" then .job += "-other"
    elif $scenario == "release-profile" then .ref = "release" | .job = "deploy-production"
    elif $scenario == "prod-alias" or $scenario == "prod-ambiguous" then .job = "deploy-production"
    elif $scenario == "prod-intranet" then .job = "deploy-intranet-production"
    elif $scenario == "prod-other-env" then .environment = "staging"
    elif $scenario == "prod-other-ref" then .ref = "test"
    elif $scenario == "prod-tag" then .tag = true
    elif $scenario == "prod-custom" then .job = "publish live" | .environment = "live/DE"
    elif $scenario == "prod-branch" then .ref = "release/next" | .head = ("0" * 39 + "5") | .sha = .head
    else . end;

def graphql_prod($query; $scenario):
  .data.project.fullPath as $path
  | if ($query | contains("prodHead:")) == false then .
    elif $scenario == "prod-unsupported" then {errors:[{extensions:{code:"undefinedField"}}]}
    elif $scenario == "prod-denied" and ($path | endswith("/alpha")) then
      .data.project.prod = null | .errors = [{path:["project","prod"], message:"restricted"}]
    else evidence($scenario) as $e
      | if ($query | contains("prodHead: commit(ref: \"refs/heads/\($e.ref)\")") or $scenario == "prod-other-ref")
        then . else error("wrong head") end
      | .data.project.repository.prodHead = {sha:$e.head}
      | {id:"gid://gitlab/Ci::Build/55", name:$e.job, status:($e.status | ascii_upcase),
         createdByTag:$e.tag, pipeline:{id:"gid://gitlab/Ci::Pipeline/44"}} as $job
      | {id:"gid://gitlab/Ci::Pipeline/44", ref:$e.ref, sha:$e.sha, job:$job,
         status:"SUCCESS",createdAt:"2026-12-10T12:00:00Z"} as $record
      | if $query | contains("prod: environment(") then
          if $query | contains("prod: pipelines") then error("unexpected pipeline") else . end
          | .data.project.prod = (if $scenario == "prod-none" then null else
            {name:$e.environment, deployments:{nodes:[$record + {iid:"66",tag:$e.tag,status:($e.deployment | ascii_upcase)}]}} end)
        elif $query | contains("prod: pipelines(ref: \"\($e.ref)\", refType: HEADS, first: 1)") or $scenario == "prod-other-ref" then
          ([$query | match("(?:(job[0-9]+): )?job\\(name: \"([^\"]+)\"\\)";"g")
            | (.captures | map(.string)) as [$field,$name]
            | {key:($field // "job"), value:(
                if $name == $e.job then $job
                elif $scenario == "prod-ambiguous" and $name == "release-alternate" then $job + {name:$name,status:"MANUAL"}
                else null end)}] | from_entries) as $fields
          | if $fields == {} then error("missing job selection") else . end
          | .data.project.prod = {nodes:(if $scenario == "prod-none" then [] else [($record | del(.job)) + $fields] end)}
        else error("unexpected query") end
    end;

def rest_prod($kind; $scenario):
  evidence($scenario) as $e
  | {id:44, sha:$e.sha, ref:$e.ref, status:"success",created_at:"2026-12-10T12:00:00Z"} as $pipeline
  | {id:55, name:$e.job, status:$e.status, ref:$e.ref, tag:$e.tag, commit:{id:$e.sha}, pipeline:$pipeline} as $job
  | if $scenario == "prod-none" then []
    elif $kind == "pipelines" then [$pipeline]
    elif $kind == "jobs" then [$job]
    elif $kind == "deployments" then
      [{iid:66, status:$e.deployment, ref:$e.ref, sha:$e.sha, environment:{name:$e.environment}, deployable:$job}]
    else error("unexpected endpoint") end;

# A retried manual job can finish after a newer pipeline. Include unrelated
# builds and tag jobs so careless first-success selection fails the test.
def history_jobs($scenario; $page):
  evidence($scenario) as $e
  | ("0" * 39 + "2") as $old
  | {id:50, name:$e.job, status:"success", ref:$e.ref, tag:false,
     commit:{id:$old}, pipeline:{id:40,ref:$e.ref,sha:$old},
     started_at:"2026-12-08T09:05:00Z",finished_at:"2026-12-08T09:10:00Z"} as $prior
  | {id:55, name:$e.job, status:$e.status, ref:$e.ref, tag:false,
     commit:{id:$e.sha},pipeline:{id:44,ref:$e.ref,sha:$e.sha},
     started_at:"2026-12-10T12:00:02Z",finished_at:"2026-12-10T12:00:22Z"} as $latest
  | if $scenario | startswith("shared-") then shared_jobs($scenario; $page)
    elif $scenario == "mixed-main" then
      [($prior | .name = "deploy-ci" | .ref = "ci" | .pipeline.ref = .ref),
       ($latest | .name = "deploy-ci" | .ref = "master" | .pipeline.ref = .ref)]
    elif $scenario == "group-builders" then
      [($prior | .name = "publish-preview" | .ref = "develop" | .pipeline.ref = .ref),
       ($prior | .id = 51 | .name = "publish-live" | .ref = "release" | .pipeline.ref = .ref)]
    elif $scenario == "prod-none" or $scenario == "history-limit" then []
    elif $page == 2 then [$prior]
    else [($latest | .id = 88 | .name = "other" | .status = "success"),
          ($latest | .id = 87 | .tag = true | .status = "success"),
          ($latest | .id = 86 | .ref = "test" | .status = "success"),
          (if $scenario == "prod-manual" then empty else $latest end),
          (if $scenario == "history-page" then empty else $prior end),
          (if $scenario == "history-time" then $prior | .id = 47 | .finished_at = "2026-12-11T12:00:00.000+00:00" else empty end)]
    end;

def history_deployment($scenario):
  (if $scenario == "ok" or $scenario == "prod-alias" then rest_prod("jobs"; $scenario)[0]
   else history_jobs($scenario; 2)[0] end) as $job
  | if $job == null then [] else
      [{iid:(if $scenario == "ok" then 66 else 60 end),status:"success",ref:$job.ref,sha:$job.commit.id,deployable:$job,
        environment:{name:"production"},finished_at:$job.finished_at}]
    end;

def graphql_history($user; $scenario):
  if $scenario == "history-unsupported" then {errors:[{extensions:{code:"undefinedField"}}]}
  elif $scenario == "history-denied" or ($scenario == "shared-denied" and .variables.after != null) then {errors:[{path:["project","jobs"],message:"forbidden"}]}
  elif (.query | startswith("query ItotadoriDeploymentHistory")) then
    if .variables.env != "production" or (.query | contains("lastDeployment(status: SUCCESS)") | not)
      then error("wrong deployment history query") else . end
    | (history_deployment($scenario)[0]) as $old
    | {data:($user + {project:{env:{name:"production",last:(if $old == null then null else
      {iid:($old.iid|tostring),ref:$old.ref,sha:$old.sha,status:"SUCCESS",tag:false,finishedAt:$old.finished_at,
       job:{id:("gid://gitlab/Ci::Build/" + ($old.deployable.id|tostring)),name:$old.deployable.name,status:"SUCCESS",
            pipeline:{id:("gid://gitlab/Ci::Pipeline/" + ($old.deployable.pipeline.id|tostring))}}}
      end)}}})}
  else
    (if .variables.after == null then 1 else (.variables.after | tonumber) end) as $page
    | (history_jobs($scenario; $page) | map({
        id:("gid://gitlab/Ci::Build/" + (.id|tostring)),name,status:(.status | ascii_upcase),
        createdByTag:.tag,refName:.ref,startedAt:.started_at,finishedAt:.finished_at,
        pipeline:{id:("gid://gitlab/Ci::Pipeline/" + (.pipeline.id|tostring)),commit:{sha:.commit.id}}
      })) as $jobs
    | {data:($user + {project:{jobs:{nodes:$jobs,pageInfo:{
        hasNextPage:((($scenario == "history-page" or ($scenario | startswith("shared-"))) and $page == 1) or $scenario == "history-limit"),
        endCursor:(($page + 1) | tostring)}}}})}
  end;
