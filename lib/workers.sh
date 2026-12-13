#!/usr/bin/env bash
# A worker processes one project at a time and issues one request at a time.
# Discovery finishes before the pool opens. Branch, stage and fallback reads
# therefore share the same global limit. File searches retain their scan-wide
# byte budget and are never submitted to this package-scan pool.
scan_queue_entry() {
  local path=$1 id=$2 kind=$3 jobs
  if [[ $kind == target ]]; then scan_target "$path" "$id"
  elif [[ -n $view ]]; then view_project "$path" "$id"
  else
    project_failed=false
    jobs=$(project_jobs "$path" "$default_jobs")
    if [[ $kind == true ]]; then record_empty_project "$path" "$jobs"
    else scan_project "$id" "$path" "$jobs"; fi
  fi
}

# These values are local to each worker. HTTP attempts and transfer timings
# are recorded independently by the transport, including interrupted requests.
worker_counters=(project_count lockfiles_read cache_hits cache_bytes cache_downloads fallbacks)

save_worker_counts() {
  local counter
  for counter in "${worker_counters[@]}"; do printf '%s\n' "${!counter:-0}"; done
  printf '%s\n' "$incomplete"
}

project_worker() {
  # The parent started this job in its own process group. Leave every
  # descendant, including curl and pipelines, inside that group.
  set +m
  trap - EXIT HUP INT TERM
  local index=$1 name counter
  work="$scan_work/workers/$1/tmp"
  shift
  transfer_pid=''
  incomplete=0
  for counter in "${worker_counters[@]}"; do printf -v "$counter" '%d' 0; done
  trap 'save_worker_counts > "$work/../counts"; exit 1' HUP INT TERM
  for name in project-jobs view-plans; do
    if [[ -f $scan_work/$name ]]; then ln -s "$scan_work/$name" "$work/$name"; fi
  done
  if [[ -z $view ]]; then cp "$scan_work/columns" "$work/columns"; fi
  scan_queue_entry "$@"
  # Publish only complete project output. Discard large raw responses as
  # soon as possible, keeping only the small report fragments for the merge.
  for name in data observations not-configured; do
    if [[ -f $work/$name ]]; then mv "$work/$name" "$scan_work/workers/$index/$name"; fi
  done
  save_worker_counts > "$work/../counts"
}

collect_worker_counts() {
  local counts=$1 counter amount
  [[ -f $counts ]] || return 0
  {
    for counter in "${worker_counters[@]}"; do
      IFS= read -r amount || return 1
      if [[ $counter != project_count || ${2:-} != failed ]]; then
        printf -v "$counter" '%d' "$(( ${!counter:-0} + amount ))"
      fi
    done
    IFS= read -r amount || return 1
    if (( amount )); then incomplete=1; fi
  } < "$counts"
}

# Reconstruct only unknown observations from the plan if a worker crashes.
# The coordinator never substitutes partial or unverified deployment evidence.
failed_worker_result() {
  local path=$1 jobs
  problem "$path: $ITO_PROJECT_WORKER_FAILED"
  if [[ -z $view ]]; then
    jobs=$(project_jobs "$path" "$default_jobs")
    record_unavailable "$path" unknown "$jobs"
  else
    jq -c --arg path "$path" '
      .projects[$path] // .default
      | ((.branches[] | {kind:"branch", name:.branch, branch}),
         (.stages[] | select(has("job")) | {kind:"stage", name, branch:.source_branch, job:(.job|strings // null),
                                             job_id:null, last_attempt:null}))
      | . + {source:$path, sha:null, status:"unknown", packages:{}}
    ' "$work/view-plans" >> "$work/observations"
    jq -c --arg path "$path" '(.projects[$path] // .default).stages[] | select(has("job") | not)
      | {source:$path, stage:.name}' "$work/view-plans" >> "$work/not-configured"
    project_count=$((project_count + 1))
  fi
}

reap_workers() {
  local index pid
  progress_heartbeat
  for index in "${!worker_pids[@]}"; do
    pid=${worker_pids[index]}
    if kill -0 "$pid" 2>/dev/null; then continue; fi
    if wait "$pid"; then
      collect_worker_counts "$scan_work/workers/$index/counts"
    else
      # The shell may have died before its curl or helpers. End the old
      # process group before returning this slot to the pool.
      if kill -TERM -- "-$pid" 2>/dev/null; then
        sleep 0.1
        kill -KILL -- "-$pid" 2>/dev/null || :
      fi
      close_worker_transfer "$scan_work/workers/$index/tmp"
      : > "$scan_work/workers/$index/failed"
      collect_worker_counts "$scan_work/workers/$index/counts" failed
      failed_worker_result "${worker_paths[index]}"
    fi
    rm -rf -- "$scan_work/workers/$index/tmp"
    unset 'worker_pids[index]' 'worker_paths[index]'
    pool_size=$((pool_size - 1))
  done
}

stop_scan_workers() {
  [[ ${pool_active:-false} == true ]] || return 0
  local pid index
  # jobs also includes a worker signalled between its launch and PID assignment.
  jobs -p > "$scan_work/worker-pids"
  for index in "${!worker_pids[@]}"; do printf '%s\n' "${worker_pids[index]}" >> "$scan_work/worker-pids"; done
  LC_ALL=C sort -u -o "$scan_work/worker-pids" "$scan_work/worker-pids"
  while IFS= read -r pid; do
    kill -TERM -- "-$pid" 2>/dev/null || :
  done < "$scan_work/worker-pids"
  sleep 0.1
  # A transfer may be blocked or ignore TERM. Kill its whole process group
  # before reaping each shell and releasing the shared private directory.
  while IFS= read -r pid; do
    kill -KILL -- "-$pid" 2>/dev/null || :
    wait "$pid" 2>/dev/null || :
  done < "$scan_work/worker-pids"
  for index in "${!worker_pids[@]}"; do
    collect_worker_counts "$scan_work/workers/$index/counts" || :
  done
  pool_active=false
}

scan_project_queue() {
  local path id kind total index=0 name
  local queue="$scan_work/scan-queue"
  # A changing paginated group can contain the same project more than once.
  awk -F '\t' '!seen[$1]++' "$work/queue" > "$queue"
  total=$(wc -l < "$queue")
  progress_plan "$queue" "$total"
  if (( concurrency <= 1 || total <= 1 )); then
    while IFS=$'\t' read -r path id kind; do
      index=$((index + 1))
      progress_project "$index" "$total"
      scan_queue_entry "$path" "$id" "$kind"
      progress_heartbeat
    done < "$queue"
    return 0
  fi

  mkdir "$scan_work/workers"
  worker_pids=()
  worker_paths=()
  pool_size=0
  pool_active=true
  while IFS=$'\t' read -r path id kind; do
    while (( pool_size >= concurrency )); do
      reap_workers
      if (( pool_size >= concurrency )); then sleep 0.05; fi
    done
    index=$((index + 1))
    progress_project "$index" "$total"
    mkdir -p "$scan_work/workers/$index/tmp"
    # Monitor mode allocates a process group even on macOS Bash 3.2.
    # Disable it again so the parent's foreground remains interruptible.
    worker_paths[index]=$path
    set -m
    project_worker "$index" "$path" "$id" "$kind" </dev/null &
    worker_pids[index]=$!
    set +m
    pool_size=$((pool_size + 1))
  done < "$queue"
  while (( pool_size )); do
    reap_workers
    if (( pool_size )); then sleep 0.05; fi
  done
  pool_active=false
  for ((index=1; index<=total; index++)); do
    [[ ! -f $scan_work/workers/$index/failed ]] || continue
    for name in data observations not-configured; do
      if [[ -f $scan_work/workers/$index/$name ]]; then
        cat "$scan_work/workers/$index/$name" >> "$work/$name"
      fi
    done
  done
}
