#!/usr/bin/env bash
# Stage scans and doctor share the same GitLab history queries.
# Shared by standalone and first-page queries so both carry identical evidence.
history_job_fields='nodes { id name status refName createdByTag startedAt finishedAt pipeline { id commit { sha } } } pageInfo { hasNextPage endCursor }'

history_query() {
  jq -n --arg path "$1" --arg cursor "$2" --arg env "$3" --arg fields "$history_job_fields" '
    if $env == "" then
      {query:("query ItotadoriJobHistory($path: ID!, $after: String) { currentUser { id } project(fullPath: $path) {
        jobs(first: 100, after: $after) { " + $fields + " } } }"),
       variables:{path:$path, after:(if $cursor == "" then null else $cursor end)}}
    else
      {query:"query ItotadoriDeploymentHistory($path: ID!, $env: String!) { currentUser { id } project(fullPath: $path) {
        env: environment(name: $env) { name last: lastDeployment(status: SUCCESS) { iid ref sha status tag
        createdAt finishedAt job { id name status finishedAt pipeline { id } } } } } }",
       variables:{path:$path,env:$env}}
    end' > "$work/request"
}

doctor_history() {
  local source=$1 id=$2 jobs=$3 page=1 cursor='' next encoded='' graphql=false url context
  context="$(printf "$ITO_S_PROD_HISTORY" "$source")"
  history_state=error
  if [[ -z $id ]]; then graphql=true; fi
  if [[ -n $prod_environment ]]; then
    encoded=$(jq -nr --arg env "$prod_environment" '$env | @uri')
  fi
  while :; do
    if [[ $graphql == true ]]; then
      history_query "$source" "$cursor" "$prod_environment"
      graphql_request
      if [[ ( $gql_state == unsupported || $gql_state == retry ) && $api_mode == auto ]]; then
        # Retry the history only. A fallback must not repeat the project scan.
        id=$(jq -r -L "$root/lib" 'include "evidence"; .data.project.id | git_id // empty' "$work/bundle")
        if [[ -z $id ]]; then problem "$(printf "$ITO_S_MISSING_PROJECT_ID_FOR_REST" "$context")"; return; fi
        printf "$ITO_S_GRAPHQL_DOES_NOT_SUPPORT_HISTORY_SWITCHING_TO_REST" "$context" >&2
        fallbacks=$((fallbacks + 1))
        graphql=false
        page=1
        : > "$work/history"
        continue
      elif [[ $gql_state != ok ]]; then
        problem "$context: $gql_reason."
        return
      fi
    else
      if [[ -n $encoded ]]; then
        url="$api/projects/$id/deployments?environment=$encoded&status=success&order_by=finished_at&sort=desc&per_page=1"
      else
        url="$api/projects/$id/jobs?per_page=100&page=$page"
      fi
      api_get "$url" "$context" || return 0
      if [[ $http_status != 200 ]]; then http_problem "$context"; return; fi
    fi
    if ! jq -ces -L "$root/lib" --argjson graphql "$graphql" --arg branch "$prod_branch" \
        --argjson jobs "$jobs" --arg environment "$prod_environment" -f "$root/lib/history.jq" \
        "$work/body" > "$work/history-page" 2>/dev/null; then
      problem "$(printf "$ITO_S_INVALID_DATA" "$context")"
      return
    fi
    jq -c '.records[]' "$work/history-page" >> "$work/history"
    if [[ -n $prod_environment ]]; then break; fi
    if [[ $graphql == true ]]; then
      next=$(jq -r '.next // empty' "$work/history-page")
      if [[ -n $next && $next == "$cursor" ]]; then problem "$(printf "$ITO_S_REPEATED_PAGE_CURSOR" "$context")"; return; fi
      cursor=$next
    elif ! next=$(next_page "$page" "$(jq -r '.count' "$work/history-page")"); then
      problem "$(printf "$ITO_S_INVALID_NEXT_JOB_PAGE" "$context")"
      return
    fi
    if [[ -z $next ]]; then break; fi
    if (( page >= 3 )); then history_state=limited; return 0; fi
    page=$((page + 1))
  done
  history_state=complete
}
