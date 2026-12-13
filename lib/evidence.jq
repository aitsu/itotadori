# Permit only numeric IDs and validated hashes in locally constructed GitLab links.
def sha:
  type == "string" and test("^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$");

def git_id:
  tostring | split("/")[-1] | if test("^[1-9][0-9]*$") then . else null end;

def state:
  if type == "string" and test("^[A-Za-z_]+$") then ascii_downcase else null end;

def allowed_job($jobs): . as $name | $jobs | index($name) != null;

def job_field: if . == 0 then "job" else "job" + tostring end;

def prod_label:
  {manual:$ENV.ITO_AWAITING_MANUAL_ACTION, running:$ENV.ITO_RUNNING, pending:$ENV.ITO_PENDING, failed:$ENV.ITO_FAILED,
   canceled:$ENV.ITO_CANCELED, skipped:$ENV.ITO_SKIPPED, different_commit:$ENV.ITO_DIFFERENT_COMMIT,
   different_ref:$ENV.ITO_DIFFERENT_BRANCH, different_environment:$ENV.ITO_DIFFERENT_ENVIRONMENT, tag:$ENV.ITO_TAG_INSTEAD_OF_BRANCH,
   no_pipeline:$ENV.ITO_NO_PIPELINE, no_job:$ENV.ITO_JOB_MISSING, ambiguous_job:$ENV.ITO_AMBIGUOUS_JOB, no_deployment:$ENV.ITO_NO_DEPLOYMENT,
   no_environment:$ENV.ITO_ENVIRONMENT_MISSING, no_branch:$ENV.ITO_SOURCE_BRANCH_MISSING, no_lock:$ENV.ITO_LOCKFILE_MISSING,
   access_denied:$ENV.ITO_ACCESS_DENIED, network_error:$ENV.ITO_NETWORK_ERROR, check_failed:$ENV.ITO_VERIFICATION_ERROR,
   conflict:$ENV.ITO_CONFLICTING_EVIDENCE, unsupported:$ENV.ITO_API_UNSUPPORTED,
   unavailable:$ENV.ITO_UNAVAILABLE, unverified:$ENV.ITO_UNCONFIRMED}[.] // $ENV.ITO_UNCONFIRMED;

def status_reason:
  if . == "manual" then "manual"
  elif . == "running" or . == "canceling" then "running"
  elif . == "pending" or . == "created" or . == "scheduled" or . == "blocked"
    or . == "waiting_for_resource" or . == "preparing" then "pending"
  elif . == "failed" or . == "canceled" or . == "skipped" then .
  else "unverified" end;

def pipeline_info:
  {pipeline:(.id | git_id), pipeline_status:(.status | state), ref, sha,
   created_at:(.created_at // .createdAt)};

def job_info:
  {job_id:(.id | git_id), name, job_status:(.status | state),
   finished_at:(.finished_at // .finishedAt), started_at:(.started_at // .startedAt)};

def deployment_info($graphql):
  (if $graphql then .job else .deployable end) as $build
  | ($build.pipeline | pipeline_info) + ($build | job_info)
    + {deployment:(.iid | git_id), ref, sha, deployment_status:(.status | state),
       created_at:(.created_at // .createdAt), finished_at:(.finished_at // .finishedAt // .deployable.finished_at // .job.finishedAt)};

# Normalize GitLab timestamps before sorting. Older manual jobs can finish
# later than jobs with larger IDs. Compare instants, not the creation order.
def instant:
  if type != "string" then null else
    (try (capture("^(?<ts>[0-9T:-]+)(?<sub>[.][0-9]+)?(?<zone>Z|[+-][0-9]{2}:[0-9]{2})$")
      | ((.ts + "Z") | fromdateiso8601) + (("0" + (.sub // "")) | tonumber)
        - (if .zone == "Z" then 0 else
             ((.zone[1:3] | tonumber) * 3600 + (.zone[4:6] | tonumber) * 60)
             * (if .zone[0:1] == "+" then 1 else -1 end) end))
    catch null) // null end;
