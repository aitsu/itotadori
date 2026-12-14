#!/usr/bin/env bash
# Sourced by bin/itotadori. Only read deployment metadata, never trigger a job.

prod_decision() {
  jq -ces -L "$root/lib" --arg kind "$1" --arg head "$3" --argjson previous "$prod_evidence" \
    --arg branch "$prod_branch" --argjson jobs "$4" --arg environment "$prod_environment" \
    -f "$root/lib/prod.jq" "$2" 2>/dev/null
}

prod_get() {
  local url=$1 context=$2
  if ! api_get "$url" "$context"; then
    prod_evidence=$(jq -c '.reason = "network_error"' <<< "$prod_evidence")
    return 1
  fi
  if [[ $http_status != 200 ]]; then
    if [[ $http_status == 401 || $http_status == 403 ]]; then
      prod_evidence=$(jq -c '.reason = "access_denied"' <<< "$prod_evidence")
    else
      prod_evidence=$(jq -c '.reason = "check_failed"' <<< "$prod_evidence")
    fi
    http_problem "$context"
    return 1
  fi
}

read_prod() {
  local kind=$1 input=$2 head=$3 context=$4 jobs=$5 result
  if ! result=$(prod_decision "$kind" "$input" "$head" "$jobs"); then
    prod_evidence='{"reason":"check_failed"}'
    problem "$(printf "$ITO_S_PRODUCTION_VERIFICATION_FAILED_OR_INCOMPLETE_DATA_S" "$context" "$kind")"
    return 1
  fi
  prod_evidence=$result
}

check_prod() {
  local id=$2 jobs=$3 head encoded url pipeline page=1 result count reason
  local context="$1 (PROD)"
  # A fallback branch can supply a lock, but cannot stand in for the deployment ref.
  local need_evidence=$include_missing
  if [[ -n ${download_mode:-} ]]; then need_evidence=true; fi
  reason=$(jq -sr --arg branch "$prod_branch" --arg action "$action" --argjson full "$need_evidence" '
      if .[-1].branch != $branch or .[-1].status == "missing_branch" then "no_branch"
      elif .[-1].status == "missing_lock" then "no_lock"
      elif .[-1].status != "ok" then "unavailable"
      elif $action != "doctor" and ($full | not) and all(.[]; (.packages | length) == 0) then "skip"
      else "check" end
    ' "$work/snapshots")
  if [[ $reason != check ]]; then
    prod_evidence=$(jq -cn --arg reason "$reason" '{reason:$reason}')
    return 0
  fi
  if [[ -z $id ]]; then
    read_prod graphql "$work/bundle" "" "$context" "$jobs" || return 0
  else
    head=$(jq -r --arg branch "$prod_branch" 'select(.name == $branch) | .sha' "$work/refs")
    if [[ -n $prod_environment ]]; then
      encoded=$(jq -nr --arg name "$prod_environment" '$name | @uri')
      url="$api/projects/$id/deployments?environment=$encoded&order_by=created_at&sort=desc&per_page=1"
      prod_get "$url" "$context" || return 0
      read_prod deployments "$work/body" "$head" "$context" "$jobs" || return 0
    else
      encoded=$(jq -nr --arg ref "$prod_branch" '$ref | @uri')
      url="$api/projects/$id/pipelines?scope=branches&ref=$encoded&order_by=id&sort=desc&per_page=1"
      prod_get "$url" "$context" || return 0
      read_prod pipelines "$work/body" "$head" "$context" "$jobs" || return 0
      pipeline=$(jq -r --arg target "$selected_project" '
        if .reason == "no_job" or ($target != "" and .reason == "different_commit")
        then .pipeline else empty end' <<< "$prod_evidence")
      if [[ -n $pipeline ]]; then
        url="$api/projects/$id/pipelines/$pipeline/jobs?per_page=100"
        while [[ -n $page ]]; do
          prod_get "$url&page=$page" "$context" || return 0
          if ! result=$(prod_decision jobs "$work/body" "$head" "$jobs"); then
            prod_evidence='{"reason":"check_failed"}'
            problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$context")"
            return
          fi
          count=$(jq -r '.next // empty' <<< "$result")
          prod_evidence=$(jq -c 'del(.next)' <<< "$result")
          if [[ -z $count ]]; then break; fi
          if ! page=$(next_page "$page" "$count"); then
            prod_evidence='{"reason":"check_failed"}'
            problem "$(printf "$ITO_S_INVALID_NEXT_JOB_PAGE" "$context")"
            return
          fi
        done
      fi
    fi
  fi
  if [[ -n $selected_project ]]; then doctor_history "$1" "$id" "$jobs"; fi
}
