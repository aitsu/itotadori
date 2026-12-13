include "evidence";

# The history query is independent of the latest pipeline check. Inspect only
# the configured job on a branch, never jobs created for a tag of the same name.
def job_record:
  if type != "object" or (.name | type) != "string" then error("invalid job") else . end
  | select(.name | allowed_job($jobs))
  | if $graphql then
      select(.refName == $branch and .createdByTag == false)
      | (.pipeline | pipeline_info) + job_info + {ref:.refName, sha:.pipeline.commit.sha}
    else
      select(.ref == $branch and .tag == false and .pipeline.ref == $branch)
      | if .commit.id and .pipeline.sha != .commit.id then error("commit mismatch") else . end
      | (.pipeline | pipeline_info) + job_info
    end
  | if (.sha | sha) and .job_status then . else error("missing job evidence") end;

def success:
  if . == null then []
  elif (.status | state) != "success" or (.sha | sha | not) then error("invalid deployment")
  else [deployment_info($graphql) + {tag:(if $graphql then .tag else .deployable.tag end)}] end;

if length != 1 then error("expected one document") else .[0] end
| if $graphql then
    if (.errors != null and .errors != []) or (.data.project | type) != "object"
    then error("history query failed") else .data.project end
    | if $environment != "" then
        if .env == null then {records:[]}
        elif .env.name != $environment or (.env | has("last") | not) then error("invalid environment")
        else {records:(.env.last | success)} end
      else .jobs
        | if (.nodes | type) != "array" or (.pageInfo.hasNextPage | type) != "boolean"
          then error("invalid job page") else . end
        | {records:[.nodes[] | job_record], next:(
            if .pageInfo.hasNextPage then
              .pageInfo.endCursor | if type == "string" and length > 0 and (test("[[:cntrl:]]") | not)
              then . else error("missing cursor") end
            else null end)}
      end
  elif type != "array" then error("invalid history page")
  elif $environment != "" then
    if length > 1 or (length == 1 and .[0].environment.name != $environment) then error("invalid environment") else . end
    | {records:(.[0] | success)}
  else {records:[.[] | job_record], count:length} end
