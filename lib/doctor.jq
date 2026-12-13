include "locale";
include "matrix";
include "evidence";

# Build links from the configured origin and project path. Ignore URLs supplied
# by the API and never print raw error messages, query parameters or job logs.
def clean: tostring | gsub("[[:cntrl:]]"; " ");
def line($title; $value):
  $title + (" " * ([1, 29 - ($title | length)] | max)) + ($value | clean);

def url($base; $kind; $id):
  $base + "/-/" + $kind + "/" + $id;

def lock_label:
  {ok:$ENV.ITO_COMPOSER_LOCK_READABLE, missing_branch:$ENV.ITO_BRANCH_MISSING, missing_lock:$ENV.ITO_LOCKFILE_MISSING,
   invalid:$ENV.ITO_INVALID_LOCKFILE, truncated:$ENV.ITO_INCOMPLETE_LOCKFILE}[.] // $ENV.ITO_READ_ERROR;

def branches($base; $snapshots):
  $columns[0][] as $column
  | ($column | resolve($snapshots)) as $ref
  | line($column.label + " " + $column.kind;
      $ref.branch + (if $column.branch != $ref.slot then " (" + $column.branch + $ENV.ITO_MISSING
                     elif $column.branch != $ref.branch then " (" + $column.branch + " → " + $ref.branch + ")"
                     else "" end) + " · " + ($ref.status | lock_label)),
    (if $ref.slot != $column.branch then
       line($ENV.ITO_INHERITED_FROM; ($columns[0][] | select(.branch == $ref.slot) | .label + " " + .kind))
     elif $ref.status != "missing_branch" and ($ref.sha | sha) then
       line("  Branch"; url($base; "tree"; ($ref.branch | split("/") | map(@uri) | join("/")))),
       line("  Commit"; url($base; "commit"; $ref.sha)),
       (if $ref.status == "ok" then line($ENV.ITO_LOCKFILE; url($base; "blob"; $ref.sha) + "/composer.lock") else empty end)
     else empty end);

def links($base):
  (if .sha | sha then line("  Commit"; url($base; "commit"; .sha)) else empty end),
  (if .pipeline then line("  Pipeline"; url($base; "pipelines"; .pipeline) +
      (if .pipeline_status then " · " + .pipeline_status else "" end)) else empty end),
  (if .job_id then line("  Job"; url($base; "jobs"; .job_id)) else empty end),
  (if .deployment then line("  Deployment"; url($base; "deployments"; .deployment)) else empty end);

def details($base):
  (if .ref then line("  Branch"; .ref) else empty end),
  (if .deployment_status then line($ENV.ITO_DEPLOYMENT_STATUS; .deployment_status) else empty end),
  (if .name then line($ENV.ITO_JOB_STATUS; (.name | clean) + " · " + (.job_status // $ENV.ITO_UNKNOWN)) else empty end),
  (if .created_at then line($ENV.ITO_CREATED; .created_at) else empty end),
  (if .started_at then line($ENV.ITO_STARTED; .started_at) else empty end),
  (if .finished_at then line($ENV.ITO_FINISHED; .finished_at) else empty end),
  links($base);

def explanation:
  {manual:$ENV.ITO_MANUAL_JOB_IS_WAITING_TO_START,
   failed:$ENV.ITO_THE_JOB_OR_DEPLOYMENT_FAILED,
   running:$ENV.ITO_RUN_IN_PROGRESS,
   pending:$ENV.ITO_RUN_WAITING_FOR_EXECUTION,
   canceled:$ENV.ITO_RUN_CANCELED,
   skipped:$ENV.ITO_RUN_SKIPPED,
   network_error:$ENV.ITO_COULD_NOT_RETRIEVE_DEPLOYMENT_DATA,
   conflict:$ENV.ITO_CONTRADICTORY_SUCCESS,
   unsupported:$ENV.ITO_UNSUPPORTED_PROD_QUERY,
   no_pipeline:$ENV.ITO_NO_VISIBLE_PIPELINE_FOR_THE_SOURCE_BRANCH,
   no_job:$ENV.ITO_THE_CONFIGURED_JOB_IS_MISSING_FROM_THIS_RUN,
   ambiguous_job:$ENV.ITO_AMBIGUOUS_PROD_JOBS,
   different_commit:$ENV.ITO_COMMIT_MISMATCH,
   different_ref:$ENV.ITO_THE_RUN_BELONGS_TO_ANOTHER_BRANCH,
   tag:$ENV.ITO_THE_RUN_WAS_CREATED_FOR_A_TAG,
   no_environment:$ENV.ITO_THE_CONFIGURED_ENVIRONMENT_IS_NOT_VISIBLE,
   no_deployment:$ENV.ITO_NO_DEPLOYMENT_FOUND_FOR_THIS_ENVIRONMENT,
   different_environment:$ENV.ITO_THE_RUN_BELONGS_TO_ANOTHER_ENVIRONMENT,
   no_branch:$ENV.ITO_THE_CONFIGURED_SOURCE_BRANCH_IS_MISSING,
   no_lock:$ENV.ITO_THE_SOURCE_BRANCH_HAS_NO_LOCKFILE,
   access_denied:$ENV.ITO_GITLAB_DENIED_ACCESS_TO_DEPLOYMENT_DATA,
   unavailable:$ENV.ITO_THE_SOURCE_OF_DEPLOYMENT_EVIDENCE_IS_UNREADABLE,
   unverified:$ENV.ITO_JOB_BRANCH_OR_COMMIT_DETAILS_ARE_AMBIGUOUS,
   check_failed:$ENV.ITO_THE_API_RETURNED_NO_USABLE_EVIDENCE,
   confirmed:$ENV.ITO_JOB_AND_COMMIT_MATCH_THE_CURRENT_SOURCE_BRANCH}[.] // prod_label;

def last_success:
  if $history_state == "error" or $history_state == "not_checked" then null
  elif $environment != "" then $history[0]
  else $history | map(select(.job_status == "success")) | max_by(.finished_at | instant) end;

# A delayed play on an older pipeline can supersede a newer pipeline's job.
# Historical evidence can invalidate a claim, but must never promote it.
def conflicting($last):
  .prod as $current
  | $current.reason == "confirmed" and $last != null
    and ($last.sha != $current.sha or $last.ref != $current.ref or $last.tag == true)
    and ($environment != "" or
      (($last.finished_at | instant) as $finished
       | ($current.finished_at | instant) as $checked
       | $finished != null and ($checked == null or $finished >= $checked)));

def history_result($base; $head; $last; $jobs):
  if $history_state == "error" then line($ENV.ITO_PROD_HISTORY; $ENV.ITO_RETRIEVAL_FAILED)
  elif $history_state == "not_checked" then line($ENV.ITO_PROD_HISTORY; $ENV.ITO_NOT_CHECKED)
  else
    (if $history_state == "limited" then
       line($ENV.ITO_PROD_HISTORY; $ENV.ITO_LIMITED_TO_THREE_PAGES_WITH_UP_TO_300_PROJECT_JOBS)
     else empty end),
    (if $environment == "" then
       ($history | map(select(.started_at != null)) | max_by(.started_at | instant)) as $attempt
       | if $attempt.job_id and $attempt.job_id == $last.job_id then
           line($ENV.ITO_LAST_STARTED_JOB; $ENV.ITO_ALSO_THE_LAST_SUCCESSFUL_JOB)
         elif $attempt then line($ENV.ITO_LAST_STARTED_JOB; $attempt.job_status), ($attempt | details($base))
         else line($ENV.ITO_LAST_STARTED_JOB; $ENV.ITO_NONE_FOUND) end
     else empty end),
    (if $environment != "" then $ENV.ITO_LAST_SUCCESSFUL_DEPLOYMENT else $ENV.ITO_LAST_SUCCESSFUL_JOB end) as $title
    | if $last == null then line($title; $ENV.ITO_NONE_FOUND)
      else line($title;
         if $last.ref != $branch or $last.tag == true then $ENV.ITO_DIFFERENT_SOURCE
         elif ($last.name | allowed_job($jobs) | not) or $last.job_status != "success" then $ENV.ITO_JOB_NOT_CONFIRMED
         elif $last.sha == $head then $ENV.ITO_CURRENT_COMMIT else $ENV.ITO_DIFFERENT_COMMIT end),
         ($last | details($base))
      end
  end;

.jobs as $jobs
| last_success as $last
| (if conflicting($last) then .prod.reason = "conflict" else . end)
| ($origin + "/" + (.source | split("/") | map(@uri) | join("/"))) as $base
| INDEX(.snapshots[]; .slot) as $snapshots
| line($ENV.ITO_PROJECT; .source),
  (if $detail then line("GitLab"; $base), branches($base; $snapshots) else empty end),
  (if $verify then
     line("PROD"; if .prod.reason == "confirmed" then format_stage($columns[0][-1].label) else .prod.reason | prod_label end),
     line($ENV.ITO_EVIDENCE; .prod.reason | explanation),
     (if $detail then
        line($ENV.ITO_SOURCE_BRANCH; $branch),
        line((if ($jobs|length) == 1 then $ENV.ITO_CONFIGURED_JOB else $ENV.ITO_CONFIGURED_JOBS end); $jobs | join(", ")),
        line($ENV.ITO_VERIFICATION; if $environment == "" then $ENV.ITO_LATEST_BRANCH_PIPELINE else "Environment " + $environment end),
        line((if $environment == "" then $ENV.ITO_JOB_IN_LATEST_PIPELINE else $ENV.ITO_LAST_DEPLOYMENT_ATTEMPT end);
             (.prod.deployment_status // .prod.job_status // (.prod.reason | prod_label))),
        (.prod | details($base)),
        history_result($base; $snapshots[$branch].sha; $last; $jobs)
      else empty end)
   elif $detail then line("PROD"; $ENV.ITO_DISABLED_ITOTADORI_VERIFY_PROD_FALSE) else empty end)
