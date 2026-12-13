include "evidence";
# Match both the job and its branch. Exclude tag pipelines, including tags
# sharing a branch name. Only a finished successful job supplies a lock SHA.
def normalize:
  if $graphql then
    {id:(.id | git_id), name, branch:.refName, tag:.createdByTag, status:(.status | state),
     sha:.pipeline.commit.sha, finished:.finishedAt}
  else
    {id:(.id | git_id), name, branch:.ref, tag, status:(.status | state),
     sha:.pipeline.sha, finished:.finished_at, consistent:(.pipeline.ref == .ref and (.commit.id == null or .commit.id == .pipeline.sha))}
  end;
(if $graphql then .data.project.jobs.nodes else . end)
| if type != "array" then error($ENV.ITO_VERIFICATION_ERROR) else .[] end
| normalize as $j | $targets[0][]
| select(.source_branch == $j.branch and $j.tag != true)
| select(if (.job | type) == "array" then (.job | index($j.name) != null) else .job == $j.name end)
| if ($j.tag != false or $j.id == null or $j.status == null or $j.consistent == false or
      ($j.status == "success" and (($j.sha | sha | not) or ($j.finished | instant) == null)))
  then error($ENV.ITO_VERIFICATION_ERROR) else $j + {stage:.name} end
