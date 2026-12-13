include "evidence";

# Keep the decision and the evidence together. History is intentionally never
# used here: a previous success cannot prove a newer attempt succeeded.
def first_record:
  if type == "array" and length <= 1 and all(.[]; type == "object")
  then .[0] else error("invalid result page") end;

def ambiguous_pipeline($head):
  {pipeline, pipeline_status, ref, sha, created_at}
  | .reason = (if .ref != $branch then "different_ref"
               elif .sha != $head then "different_commit" else "ambiguous_job" end);

def decide($head; $tag; $consistent):
  .reason = (
    if (.ref | type) != "string" or (.sha | sha | not) then "unverified"
    elif .ref != $branch then "different_ref"
    elif .sha != $head then "different_commit"
    elif $tag == true then "tag"
    elif $environment != "" and .deployment_status != "success" then .deployment_status | status_reason
    elif (.name | allowed_job($jobs) | not) then "no_job"
    elif .job_status != "success" then .job_status | status_reason
    elif $tag != false or ($consistent | not) then "unverified"
    else "confirmed" end);

def deployment($head; $graphql):
  if . == null then {reason:"no_deployment"}
  elif $graphql then .tag as $tag | deployment_info(true) | decide($head; $tag; true)
  else . as $d | .deployable as $build
    | deployment_info(false)
    | if $d.environment.name != $environment then .reason = "different_environment"
      else decide($head; $build.tag;
        $build.ref == $branch and ($build.commit.id // $build.pipeline.sha) == $head
        and ($build.pipeline.sha // $head) == $head and ($build.pipeline.ref // $branch) == $branch)
      end
  end;

def graphql:
  if any(.errors[]?; .path[0:2] == ["project","prod"] or .path[2] == "prodHead")
  then error("PROD field error") else .data.project end
  | .repository.prodHead.sha as $head
  | if ($head | sha | not) or (has("prod") | not) then error("missing PROD data")
    elif $environment != "" then
      if .prod == null then {reason:"no_environment"}
      elif .prod.name != $environment then {reason:"different_environment"}
      else .prod.deployments.nodes | first_record | deployment($head; true) end
    else (.prod.nodes | first_record) as $p
      | if $p == null then {reason:"no_pipeline"}
        elif any($jobs | keys[]; . as $index | $p | has($index | job_field) | not) then error("incomplete job evidence")
        else [$jobs | to_entries[] | . as $candidate | $p[.key | job_field]
              | select(.name == $candidate.value)] as $found
          | if ($found | length) > 1 then $p | pipeline_info | ambiguous_pipeline($head)
            else ($p | pipeline_info) + ($found[0] | job_info)
              | decide($head; $found[0].createdByTag; true) end
        end
    end;

def rest:
  if type != "array" then error("invalid result page")
  elif $kind == "deployments" then first_record | deployment($head; false)
  elif $kind == "pipelines" then
    first_record
    | if . == null then {reason:"no_pipeline"}
      elif (.id | type != "number" or . <= 0 or . != floor) or (.sha | sha | not)
        then error("invalid pipeline")
      else pipeline_info
        | .reason = (if .ref != $branch then "different_ref"
                     elif .sha != $head then "different_commit" else "no_job" end)
      end
  elif $kind == "jobs" then
    if any(.[]; type != "object" or (.name | type) != "string") then error("invalid job") else . end
    | length as $count
    | [.[] | select(.name | allowed_job($jobs))] as $found
    | ([$previous.name // empty] + [$found[].name] | unique) as $names
    | if ($names | length) > 1 then
        $previous | ambiguous_pipeline($head)
      else $found[0] as $build
        | (if $previous.name != null or $build == null then $previous
           else $previous + ($build | job_info)
             | decide($head; $build.tag;
                 ($build.pipeline.id | tostring) == $previous.pipeline and $build.ref == $branch
                 and $build.pipeline.ref == $branch and $build.pipeline.sha == $head
                 and ($build.commit.id // $head) == $head) end)
        | if .name == null or ($jobs | length) > 1 then .next = $count else . end
      end
  else error("unknown request") end;

if length != 1 then error("expected one document")
elif $kind == "graphql" then .[0] | graphql
else .[0] | rest end
