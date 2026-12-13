#!/usr/bin/env bash
# The queue already reflects catalog filters and completed group discovery.
progress_plan() {
  [[ $quiet == false ]] || return 0
  local queue=$1 total=$2 branches stages
  if [[ -n $view ]]; then
    read -r branches stages < <(jq -Rnr --slurpfile plans "$work/view-plans" '
      $plans[0] as $p | reduce inputs as $row ([0,0];
        ($p.projects[($row | split("\t")[0])] // $p.default) as $plan
        | .[0] += ($plan.branches | length)
        | .[1] += ([$plan.stages[] | select(has("job"))] | length))
      | @tsv' < "$queue")
  else
    branches=$((total * $(jq 'length' "$work/columns")))
    stages=0
    # In the legacy matrix the PROD check can depend on package coverage.
    if [[ $verify_prod == true ]]; then stages='?'; fi
  fi
  printf "$ITO_SCAN_PLAN_TOTALS" "$total" "$branches" "$stages" "$concurrency" >&2
  progress_last=$SECONDS
  progress_ready=true
}

progress_project() {
  [[ $quiet == false ]] || return 0
  printf "$ITO_SCAN_PROJECT_PROGRESS" "$1" "$2" >&2
}

progress_heartbeat() {
  [[ $quiet == false ]] && (( SECONDS - progress_last >= 10 )) || return 0
  progress_last=$SECONDS
  local lanes=("$request_metrics"/lane.*) attempts=0 active=0
  if [[ -f ${lanes[0]} ]]; then
    read -r attempts active < <(awk '$2 == "S" {s++} $2 == "F" {f++} END {print s+0, s-f}' "${lanes[@]}")
  fi
  printf "$ITO_SCAN_ACTIVITY" "$attempts" "$active" "$SECONDS" >&2
}
