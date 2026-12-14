#!/usr/bin/env bash
# Each process writes its own append-only event file. Only allowlisted operation
# names, numeric transfer measurements and immutable object IDs are recorded.
request_clock() {
  if [[ -n ${EPOCHREALTIME:-} ]]; then printf '%s\n' "${EPOCHREALTIME/,/.}"
  else jq -n now; fi
}

request_lane() {
  if [[ ${lane_owner:-} != "$work" ]]; then
    lane_file=$(mktemp "$request_metrics/lane.XXXXXXXX")
    printf '%s\n' "${lane_file##*/}" > "$work/transfer-lane"
    lane_owner=$work
    lane_sequence=0
  fi
}

# An unexpectedly dead worker cannot emit its own completion event. The
# coordinator calls this after its process group has stopped, before admitting
# a replacement. No duration or byte count is guessed for an unfinished curl.
close_worker_transfer() {
  local dir=$1 lane id
  [[ -f $dir/transfer-lane ]] || return 0
  IFS= read -r lane < "$dir/transfer-lane" || return 0
  [[ $lane =~ ^lane[.][A-Za-z0-9]+$ && -f $request_metrics/$lane ]] || return 0
  id=$(awk '$2 == "S" {open_id=$3} $2 == "F" && open_id == $3 {open_id=""} END {print open_id}' "$request_metrics/$lane")
  if [[ -n $id ]]; then
    printf '%s F %s 000 143 - - - 0 0\n' "$(request_clock)" "$id" >> "$request_metrics/$lane"
  fi
}

record_object_metric() {
  [[ ${profile:-false} == true ]] || return 0
  [[ $2 =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 0
  case $1 in object|lock|downloaded|reuse|parse|disk_hit|disk_miss) ;; *) return 0 ;; esac
  request_lane
  printf '0 O %s %s\n' "$1" "$2" >> "$lane_file"
}

request_operation() {
  # Never copy request paths, GraphQL variables, or arbitrary query text into a profile.
  if [[ $1 == graphql ]]; then
    case $(<"$work/request") in
      *'query ItotadoriGroup('* ) op=group ;;
      *'query ItotadoriRefHistory('* ) op=ref-history ;;
      *'query ItotadoriJobHistory('* ) op=job-history ;;
      *'query ItotadoriDeploymentHistory('* ) op=deployment-history ;;
      *'query ItotadoriStageLock'* ) op=stage-lock ;;
      *'query ItotadoriLockBatch('* ) op=lock-batch ;;
      *'query ItotadoriHeads('* ) op=heads ;;
      *'query ItotadoriBlobs('* ) op=blobs ;;
      *'query ItotadoriBranches('* ) op=branches ;;
      *'query ItotadoriFindTree('* ) op=tree ;;
      *'query ItotadoriGrepBlobs('* ) op=file-content ;;
      *'query ItotadoriAccess '* ) op=authentication ;;
      *'query ItotadoriProject('*|*'query ItotadoriFindProject('* ) op=project ;;
      *) op=other ;;
    esac
  else
    case $2 in
      */groups/*/projects\?*) op=group ;;
      */repository/files/*) if [[ $3 == --head ]]; then op=file-metadata; else op=file-content; fi ;;
      */repository/blobs/*) op=blobs ;;
      */repository/branches*) op=branches ;;
      */repository/tree\?*) op=tree ;;
      */jobs\?*|*/jobs) op=job-history ;;
      */deployments\?*) op=deployment-history ;;
      */pipelines*) op=pipelines ;;
      */projects/*) op=project ;;
      */user) op=authentication ;;
      *) op=other ;;
    esac
  fi
}

# Read either form of Retry-After. A very large numeric value stops the scan
# without overflowing arithmetic. Parse HTTP dates in GMT on GNU and BSD date.
retry_delay() {
  local value target
  value=$(awk 'tolower($1)=="retry-after:" {sub(/^[^:]*:[ \t]*/, ""); sub(/[ \t\r]+$/, ""); v=$0} END {print v}' "$work/headers")
  if [[ $value =~ ^[0-9]+$ ]]; then
    value=${value#"${value%%[!0]*}"}
    if (( ${#value} > 2 )); then delay=31; else delay=${value:-0}; fi
  elif [[ $value =~ ^[A-Za-z]{3},[[:space:]][0-9]{2}[[:space:]][A-Za-z]{3}[[:space:]][0-9]{4}[[:space:]][0-9:]{8}[[:space:]]GMT$ ]] &&
       target=$(LC_ALL=C date -u -d "$value" +%s 2>/dev/null || LC_ALL=C date -u -j -f '%a, %d %b %Y %T GMT' "$value" +%s 2>/dev/null); then
    delay=$((target - $(date +%s)))
    if (( delay < 0 )); then delay=0; fi
  else delay=1; fi
}

rate_limit_response() {
  local delay until
  retry_delay
  if (( delay > 30 || $1 )); then
    if mkdir "$request_metrics/stopped" 2>/dev/null; then printf '%s\n' "$ITO_RATE_LIMIT_STOPPED" >&2; fi
    return 1
  fi
  # The extra second avoids retrying early when the local clock is rounded down.
  until=$(date +%s)
  if (( delay > 0 )); then until=$((until + delay + 1)); fi
  mkdir -p "$request_metrics/until.$until"
  if mkdir "$request_metrics/throttled" 2>/dev/null; then printf '%s\n' "$ITO_RATE_LIMIT_PAUSED" >&2; fi
}

request_admitted() {
  local marker until now
  [[ ! -d $request_metrics/stopped ]] || return 1
  [[ -d $request_metrics/throttled ]] || return 0
  while [[ ! -d $request_metrics/stopped ]]; do
    now=$(date +%s)
    until=$now
    for marker in "$request_metrics"/until.*; do
      [[ -d $marker ]] || continue
      marker=${marker##*.}
      if (( marker > until )); then until=$marker; fi
    done
    # Admit at most one new attempt per second after a 429. A cancelled
    # process cannot hold a lock: every reservation expires in its own second.
    if (( until > now )); then
      sleep "$((until - now))" &
      transfer_pid=$!
      wait "$transfer_pid" || return 1
      transfer_pid=''
    elif mkdir "$request_metrics/slot.$now" 2>/dev/null; then return 0
    else sleep 0.2; fi
  done
  return 1
}

cancel_transfer() {
  local pid=${transfer_pid:-} target
  # The signal can land between starting the background curl and assigning $!.
  if [[ -z $pid && ${transfer_group:-false} == true ]]; then pid=$(jobs -p %+ 2>/dev/null) || :; fi
  [[ -n $pid ]] || return 0
  target=$pid
  if [[ ${transfer_group:-false} == true ]]; then target=-$pid; fi
  kill -TERM -- "$target" 2>/dev/null || :
  sleep 0.1
  kill -KILL -- "$target" 2>/dev/null || :
  wait "$pid" 2>/dev/null || :
  transfer_pid=''
}

download_tool() {
  python3 "$root/lib/download.py" "$scan_work" "$@"
}

api_request() {
  if [[ -z ${download_state:-} ]]; then live_request "$@"; return; fi
  local method=GET result=0 oid=''
  if [[ ${3:-} == --head ]]; then method=HEAD; fi
  http_status=$(download_tool read "$method" "$2" "$work") || result=$?
  if (( result )); then
    if [[ $download_state == offline || $result != 3 ]]; then curl_status=1; return 1; fi
    # A new commit may still reference the lock already saved for this project.
    # Fresh file metadata can avoid transferring its entire content again.
    if [[ -f $scan_work/previous.sqlite && $2 == */files/composer.lock/raw\?ref=* ]]; then
      live_request rest "${2%/raw\?*}?${2#*\?}" --head || return 1
      case $http_status in
        200) oid=$(awk 'tolower($1)=="x-gitlab-blob-id:" {gsub(/\r/,""); print $2}' "$work/headers") ;;
        404|405|501) ;;
        *) return 0 ;;
      esac
    fi
    if ! valid_oid "$oid"; then oid=''; fi
    if [[ -n $oid ]] && http_status=$(download_tool read "$method" "$2" "$work" "$oid"); then
      curl_status=0
    else
      live_request "$@" || return 1
    fi
  else curl_status=0; fi
  if [[ $download_state == capture ]]; then
    download_tool save "$method" "$2" "$work" "$http_status" "${sha:-}" "${path_json:-null}" "$oid" ||
      { curl_status=1; return 1; }
  fi
}

live_request() {
  local protocol=$1 url=$2 curl_option=${3:-} header op=other retry=0
  local code down up duration compressed decoded timestamp monitor_was_on=false
  shift 2
  if [[ $protocol == graphql ]]; then
    header="Authorization: Bearer $GITLAB_TOKEN"$'\nContent-Type: application/json'
    set -- --data-binary "@$work/request"
  else header="PRIVATE-TOKEN: $GITLAB_TOKEN"; fi
  if [[ $http_compression == true ]]; then set -- --compressed "$@"; fi
  if [[ ${profile:-false} == true ]]; then request_operation "$protocol" "$url" "$curl_option"; fi
  request_lane

  while :; do
    # In a long sequential project, refresh progress between pages. The pool
    # coordinator handles heartbeats for parallel projects.
    if [[ ${progress_ready:-false} == true && $work == "$scan_work" ]]; then progress_heartbeat; fi
    : > "$work/headers"
    : > "$work/body"
    curl_status=0
    if ! request_admitted; then http_status=429; return 0; fi
    lane_sequence=$((lane_sequence + 1))
    transfer_id="${lane_file##*.}.$lane_sequence"
    timestamp=$(request_clock)
    printf '%s S %s %s %s %d\n' "$timestamp" "$transfer_id" "$protocol" "$op" "$retry" >> "$lane_file"
    # Curl reads the auth header from stdin and ignores .curlrc. Run it as a
    # waitable child so the coordinator can interrupt an in-flight request.
    transfer_group=false
    if [[ $work == "${scan_work:-$work}" ]]; then
      [[ $- != *m* ]] || monitor_was_on=true
      transfer_group=true
      set -m
    fi
    LC_ALL=C curl -q --silent --globoff --connect-timeout 10 --max-time 120 \
      --header @- --dump-header "$work/headers" --output "$work/body" \
      --write-out '%{http_code} %{size_download} %{size_upload} %{time_total}' \
      "$@" --url "$url" <<< "$header" > "$work/curl-result" &
    transfer_pid=$!
    if [[ $transfer_group == true && $monitor_was_on == false ]]; then set +m; fi
    wait "$transfer_pid" || curl_status=$?
    transfer_pid=''
    transfer_group=false
    timestamp=$(request_clock)
    read -r code down up duration < "$work/curl-result" || :
    [[ $code =~ ^[0-9]{3}$ ]] || code=000
    [[ $down =~ ^[0-9]+([.][0-9]+)?$ ]] || down=-
    [[ $up =~ ^[0-9]+([.][0-9]+)?$ ]] || up=-
    [[ $duration =~ ^[0-9]+([.][0-9]+)?$ ]] || duration=-
    http_status=$code
    compressed=0 decoded=0
    if (( curl_status == 0 )) && [[ $http_compression == true && $curl_option != --head && $down != - ]] &&
        awk 'tolower($1)=="content-encoding:" {gsub(/\r/, ""); encoded=(NF > 1 && tolower($2)!="identity")}
             /^HTTP\// {encoded=0} END {exit !encoded}' "$work/headers"; then
      compressed=1
      decoded=$(wc -c < "$work/body")
    fi
    printf '%s F %s %s %d %s %s %s %d %d\n' \
      "$timestamp" "$transfer_id" "$code" "$curl_status" "$down" "$up" "$duration" "$compressed" "$decoded" >> "$lane_file"
    if (( curl_status != 0 )); then return 1; fi
    if [[ $http_status != 429 ]] || ! rate_limit_response "$retry"; then return 0; fi
    retry=1
  done
}
