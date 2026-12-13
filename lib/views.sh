#!/usr/bin/env bash
# Profile scans share discovery and branch readers with the original matrix.
# A stage lock is always read at the successful job SHA, never at the branch tip.

# shellcheck source=lib/view-ref-history.sh
source "$root/lib/view-ref-history.sh"

prepare_views() {
  local branches optional
  read_setting branches ITOTADORI_BRANCHES 'main,ci,test,ref'
  read_setting optional ITOTADORI_OPTIONAL_BRANCHES ''
  if [[ -f $work/catalog ]]; then cp "$work/catalog" "$work/view-catalog"; else printf '{}\n' > "$work/view-catalog"; fi
  jq -ne -L "$root/lib" --arg view "$view" --arg branches "$branches" --arg optional "$optional" \
    --arg branch_filter "$branch_filter" --arg stage_filter "$stage_filter" --slurpfile catalog "$work/view-catalog" \
    -f "$root/lib/view-plan.jq" > "$work/view-plans" || die "$ITO_INVALID_PROFILE"
  : > "$work/observations"
  : > "$work/not-configured"
}

# Resolve an ID once per project, including after an automatic GraphQL fallback.
view_rest_id() {
  local path=$1 encoded
  if [[ -n $view_id ]]; then [[ $view_id != unavailable ]]; return; fi
  view_id=unavailable
  encoded=$(jq -nr --arg p "$path" '$p | @uri')
  api_get "$api/projects/$encoded" "$path" || return 1
  if [[ $http_status != 200 ]]; then http_problem "$path"; return 1; fi
  local id
  if ! id=$(jq -er '.id | select(type == "number" and . > 0 and . == floor)' "$work/body"); then
    problem "$(printf "$ITO_S_INVALID_JSON_IN_PROJECT_DETAILS" "$path")"; return 1
  fi
  view_id=$id
}

view_history() {
  local path=$1 page=1 cursor='' next count graphql
  local active_api=$active_api retry_rest=false first=true
  : > "$work/view-jobs"
  : > "$work/job-cursors"
  while :; do
    graphql=false
    if [[ $active_api == graphql ]]; then
      graphql=true
      if [[ -f $work/initial-jobs && -z $cursor ]]; then
        mv "$work/initial-jobs" "$work/body"
        if ! jq -e '(.errors|length)==0' "$work/body" >/dev/null; then
          problem "$path: $ITO_GRAPHQL_QUERY_OR_ACCESS_ERROR."; return 1
        fi
        gql_state=ok
      elif [[ -f ${scan_work:-$work}/no-job-fields ]]; then
        gql_state=unsupported
        gql_reason=$ITO_GRAPHQL_QUERY_UNSUPPORTED_BY_THIS_INSTANCE
      else
        history_query "$path" "$cursor" ''
        graphql_request
        if graphql_missing_field 'jobs|refName|createdByTag'; then : > "${scan_work:-$work}/no-job-fields"; fi
      fi
      if [[ $gql_state != ok ]]; then
        graphql_failure "$path"
        if [[ $retry_rest != true ]]; then return 1; fi
        # Discard partial GraphQL pages before restarting this history over REST.
        active_api=rest
        retry_rest=false
        page=1
        : > "$work/view-jobs"
        continue
      fi
      if ! next=$(jq -er '.data.project.jobs.pageInfo
          | if .hasNextPage == false then "" elif .hasNextPage == true then
            .endCursor | select(type == "string" and length > 0 and (test("[[:cntrl:]]") | not))
            else empty end' "$work/body"); then
        problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$path")"; return 1
      fi
      if [[ -n $next ]] && grep -Fxq -- "$next" "$work/job-cursors"; then
        problem "$(printf "$ITO_S_REPEATED_PAGE_CURSOR" "$path")"; return 1
      fi
      printf '%s\n' "$next" >> "$work/job-cursors"
      cursor=$next
    else
      view_rest_id "$path" || return 1
      api_get "$api/projects/$view_id/jobs?per_page=100&page=$page" "$path" || return 1
      if [[ $http_status != 200 ]]; then http_problem "$path"; return 1; fi
      if ! count=$(jq -er 'arrays | length' "$work/body") || ! next=$(next_page "$page" "$count"); then
        problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$path")"; return 1
      fi
      page=$next
    fi
    if ! jq -c -L "$root/lib" --argjson graphql "$graphql" --slurpfile targets "$work/view-stages" \
          -f "$root/lib/view-jobs.jq" "$work/body" >> "$work/view-jobs"; then
      problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$path")"; return 1
    fi
    [[ -n $next ]] || break
    # Sample the first project page. With many unrelated builds and fewer
    # target pipelines than one pipeline page, scanning just the refs can win.
    if [[ $first == true && $graphql == true && ! -f ${scan_work:-$work}/no-ref-history ]] &&
      jq -e --slurpfile targets "$work/view-stages" '
        ($targets[0] | map(.source_branch) | unique) as $refs
        | .data.project.jobs.nodes | select(length >= 100)
        | map(select(.refName as $r | $refs | index($r)))
        | length <= 25 and (map(.pipeline.id) | unique | length) < 8' "$work/body" >/dev/null; then
      if view_ref_history "$path"; then return 0; fi
    fi
    first=false
  done
}

# A batch contains commits from exactly one project. The immutable SHAs come
# from branch discovery or completed deployment jobs, never from display names.
view_graphql_locks() {
  local path=$1 shas=$2 metadata=$3 fields sha status count
  local active_api=$active_api retry_rest=false
  if [[ $active_api == rest ]]; then view_rest_locks "$path" "$shas"; return; fi
  count=$(jq length <<< "$shas")
  fields="rawBlob rawSize"
  if [[ $metadata == true && ! -f ${scan_work:-$work}/no-blob-oid ]]; then fields="oid rawSize"; else metadata=false; fi
  jq -n --arg p "$path" --argjson shas "$shas" --arg fields "$fields" '
    $shas | to_entries | map("lock\(.key): blobs(paths: [\"composer.lock\"], ref: \(.value|@json), first: 1) { nodes { \($fields) } }")
    | {variables:{path:$p},query:("query ItotadoriLockBatch($path: ID!) { currentUser { id } project(fullPath: $path) { fullPath repository { " + join(" ") + " } } }")}
  ' > "$work/request"
  graphql_request
  if [[ $metadata == true ]] && graphql_missing_field oid; then
    : > "${scan_work:-$work}/no-blob-oid"
    printf "$ITO_GRAPHQL_BLOB_FALLBACK" "$path" >&2
    view_graphql_locks "$path" "$shas" false
    return
  fi
  # A server-side complexity/size limit can be narrower than our cap.
  if (( count > 1 )) && graphql_over_limit; then
    view_graphql_locks "$path" "$(jq -c '.[:(length/2|floor)]' <<< "$shas")" "$metadata"
    view_graphql_locks "$path" "$(jq -c '.[(length/2|floor):]' <<< "$shas")" "$metadata"
    return
  fi
  if [[ $gql_state != ok && $gql_state != partial ]]; then
    graphql_failure "$path"
    if [[ $retry_rest == true ]]; then view_rest_locks "$path" "$shas"; fi
    return 0
  fi
  if ! jq -c -L "$root/lib" --arg project "$path" --argjson packages "$packages" --argjson shas "$shas" \
      --argjson metadata "$metadata" --argjson profile "$profile" -f "$root/lib/view-locks.jq" "$work/body" > "$work/snapshots"; then
    problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$path")"
    return 0
  fi
  if [[ $metadata == true ]]; then
    graphql_cache_locks "$path"
    if [[ $retry_rest == true ]]; then view_rest_locks "$path" "$shas"; return; fi
  else
    graphql_inline_rows "$work/body" "$path"
  fi
  while IFS=$'\t' read -r sha status; do
    case $status in
      ok)
        lockfiles_read=$((lockfiles_read + 1))
        ;;
      missing_lock) ;;
      retry_rest) view_rest_locks "$path" "[\"$sha\"]" ;;
      invalid) problem "$(printf "$ITO_S_INVALID_JSON_OR_COMPOSER_LOCKFILE_STRUCTURE" "$path ($sha)")" ;;
      truncated)
        if [[ $api_mode == auto ]]; then
          fallbacks=$((fallbacks + 1))
          view_rest_locks "$path" "[\"$sha\"]"
        else problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$path")"; fi ;;
      *) problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$path ($sha)")" ;;
    esac
  done < <(jq -r '[.sha,.status] | @tsv' "$work/snapshots")
  # A successful REST rescue above takes precedence over a truncated response.
  jq -c --arg mode "$api_mode" 'select(.status != "retry_rest" and (($mode == "auto" and .status == "truncated")|not))
    | if .status == "invalid" or .status == "truncated" then .status="unknown" else . end
    | {sha,status,packages}' "$work/snapshots" >> "$work/view-locks"
}

view_rest_locks() {
  local path=$1 shas=$2 sha lock_status
  view_rest_id "$path" || return 0
  while IFS= read -r sha; do
    lock_status=unknown
    : > "$work/lock-rows"
    scan_ref "$api/projects/$view_id/repository" "$path ($sha)" "$sha"
    jq -cs --arg sha "$sha" --arg status "$lock_status" '
      {sha:$sha,status:$status,packages:(if $status == "ok" then INDEX(.[]; .package) else {} end)}' \
      "$work/lock-rows" >> "$work/view-locks"
  done < <(jq -r '.[]' <<< "$shas")
}

view_resolve_locks() {
  local path=$1 shas sha metadata=false count
  : > "$work/view-locks"
  jq -sr 'map(select(.status=="pending") | .sha) | group_by(.)[] | .[1:][]' "$work/project-observations" |
    while IFS= read -r sha; do record_object_metric reuse "$sha"; done
  jq -sr 'map(select(.status=="pending") | .sha) | unique[]' "$work/project-observations" > "$work/view-shas"
  count=$(wc -l < "$work/view-shas")
  if [[ -n $cache_hash_tool ]] && { [[ $cache_enabled == true ]] || (( count > 1 )); }; then metadata=true; fi
  while IFS= read -r sha; do record_object_metric object "$sha"; done < "$work/view-shas"
  while IFS= read -r shas; do
    if [[ $active_api == graphql ]]; then view_graphql_locks "$path" "$shas" "$metadata"
    else view_rest_locks "$path" "$shas"; fi
  done < <(jq -Rnc '[inputs] | range(0;length;4) as $i | .[$i:$i+4]' "$work/view-shas")
  jq -nc --slurpfile locks "$work/view-locks" --slurpfile obs "$work/project-observations" '
    INDEX($locks[]; .sha) as $index | $obs[] |
    if .status == "pending" then . + ($index[.sha] // {status:"unknown",packages:{}}) else . end' >> "$work/observations"
}

view_stages() {
  local path=$1 history_ok=true
  view_history "$path" || history_ok=false
  jq -c -n -L "$root/lib" --arg path "$path" --argjson complete "$history_ok" \
    --slurpfile jobs "$work/view-jobs" --slurpfile targets "$work/view-stages" '
    include "evidence";
    $targets[0][] as $stage | [$jobs[] | select(.stage == $stage.name)] as $runs
    | (if $complete then ($runs | map(select(.status == "success")) | max_by((.finished | instant), (.id | tonumber))) else null end) as $last
    | {source:$path,kind:"stage",name:$stage.name,branch:$stage.source_branch,
       job:($last.name // ($stage.job | strings) // null),
       sha:$last.sha,job_id:$last.id,last_attempt:(if $complete then ($runs | max_by(.id | tonumber) | .status) else null end),
       status:(if $last then "pending" elif $complete then "no_deployment" else "unknown" end),packages:{}}
  ' >> "$work/project-observations"
}

view_project() {
  local path=$1 view_id=${2:-} start_count=$project_count
  project_failed=false
  retry_rest=false
  : > "$work/project-observations"
  rm -f -- "$work/initial-jobs"
  jq -c --arg path "$path" '.projects[$path] // .default' "$work/view-plans" > "$work/view-plan"
  jq '.branches' "$work/view-plan" > "$work/columns"
  jq '[.stages[] | select(has("job"))]' "$work/view-plan" > "$work/view-stages"
  jq -c --arg path "$path" '.stages[] | select(has("job") | not) | {source:$path,stage:.name}' \
    "$work/view-plan" >> "$work/not-configured"
  if jq -e 'length > 0' "$work/columns" >/dev/null; then
    if [[ $active_api == graphql ]]; then graphql_project "$path" '[]'; fi
    if [[ $active_api == rest || $retry_rest == true ]]; then
      if view_rest_id "$path"; then scan_project "$view_id" "$path" '[]'; fi
    fi
    if (( project_count == start_count )); then record_unavailable "$path" unknown '[]'; fi
  fi
  retry_rest=false
  if jq -e 'length > 0' "$work/view-stages" >/dev/null; then view_stages "$path"; fi
  view_resolve_locks "$path"
  project_count=$((start_count + 1))
}

finish_views() {
  jq -cs -L "$root/lib" --argjson packages "$packages" --argjson selection "$selection" \
    --arg coverage "$coverage" --arg format "$format" --argjson with_info "$with_project_info" --slurpfile info "$work/project-info" \
    -f "$root/lib/view-report.jq" "$work/observations" > "$work/report"
  if [[ $csv_mode == --csv-only ]]; then render_scan_rows csv
  elif [[ $format == json ]]; then jq '.rows' "$work/report"
  else render_scan_rows table; fi
  if [[ $csv_mode == --with-csv ]]; then write_scan_csv; fi
  printf "$ITO_SUMMARY" >&2
  jq -sr -L "$root/lib" 'include "locale"; group_by(.stage)[] |
    localized($ENV.ITO_STAGE_NOT_CONFIGURED; [.[0].stage,(map(.source) | unique | length)])' "$work/not-configured" >&2
  jq -r -L "$root/lib" 'include "locale"; localized($ENV.ITO_VIEW_TOTALS; [.matches,(.rows|length)])' "$work/report" >&2
  if jq -e '.invalid_versions > 0' "$work/report" >/dev/null; then problem "$ITO_VERSION_EVALUATION_FAILED"; fi
  if (( incomplete )); then printf "$ITO_ITOTADORI_SCAN_INCOMPLETE" >&2; fi
  return "$incomplete"
}
