#!/usr/bin/env bash
# The transfer journal is entirely synthetic. Account for overlap, a completed
# GraphQL error and an interrupted request independently of scheduler timing.
(
  root=$tmp/checkout
  # shellcheck source=lib/language.sh
  source "$root/lib/language.sh"
  select_language --lang en
  metrics=$tmp/test-metrics
  mkdir "$metrics"
  printf '3\n5\n' > "$metrics/durations"
  cat > "$metrics/timeline" <<'EVENTS'
0 G b
0 G b
0 O object abc
0 O object abc
0 O lock abc
0 O downloaded abc
0 O reuse abc
0 O parse abc
0 O disk_hit abc
0 O disk_miss def
1001 S a rest blobs 0
1002 S b graphql project 0
1004 F a 200 0 70 0 3 0 0
1007 F b 200 0 20 10 5 1 50
1009 S c rest blobs 1
EVENTS
  LC_ALL=C awk -v start=1000 -v end=1010 -v metrics="$metrics" -v profile=true \
    -f "$root/lib/transfer-statistics.awk" "$metrics/timeline" > "$tmp/stats-out"
  grep -Fq 'Started 3 | Completed 2 | Interrupted 1 | Failed 1 | Retried 1' "$tmp/stats-out"
  grep -Fq 'Max. parallel 2' "$tmp/stats-out"
  grep -Fq 'API active 7.000 s | Outside API 3.000 s | Cumulative curl 8.000 s' "$tmp/stats-out"
  grep -Fq 'Hits 1 | Misses 1 | Hit rate 50.0%' "$tmp/stats-out"
  grep -Fq 'Reused package inventories 1' "$tmp/stats-out"
  grep -Fq 'Median 4.000 s | P95 5.000 s' "$tmp/stats-out"
  grep -Fq 'Known Git objects 1 | Unique lock identities 1 | Unique downloaded locks 1 | Reused lookups or downloads 1' "$tmp/stats-out"
  grep -Fq 'Operation rest.blobs | Attempts 2' "$metrics/operations"
  grep -Fxq '2 1 0 0 1' "$metrics/counts"
)
ok 'profiling counts overlap, percentiles, open attempts, operations and unique immutable identities'

(
  : > "$config"
  export ITOTADORI_API_MODE=graphql ITOTADORI_HTTP_COMPRESSION=true ITOTADORI_CACHE=false ITOTADORI_LANG=en
  export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha
  export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN" ITOTADORI_SCENARIO=ok
  unset GITLAB_GROUP ITOTADORI_VIEW ITOTADORI_STAGES ITOTADORI_PROJECT_INFO ITOTADORI_BUILDERS_FILE
  export RATE_FIXTURE="$tmp/rate-test" FALLBACK_CURL="$PWD/tests/mock-bin/curl"
  mkdir -p "$RATE_FIXTURE/bin"
  cat > "$RATE_FIXTURE/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -eu
if [[ $RATE_TEST == interrupt ]]; then
  sleep 40 &
  sleeper=$!
  printf '%d\n' "$sleeper" > "$RATE_FIXTURE/child"
  wait "$sleeper"
  exit
fi
printf '%s\n' "$(date +%s)" >> "$RATE_FIXTURE/sent"
if [[ $RATE_TEST == parallel ]]; then
  request=''
  for arg in "$@"; do case $arg in @*request) request=${arg#@} ;; esac; done
  project=$(jq -r '.variables.path | split("/")[-1]' "$request")
  if ! mkdir "$RATE_FIXTURE/first-$project" 2>/dev/null; then
    date +%s >> "$RATE_FIXTURE/resumed"
    exec "$FALLBACK_CURL" "$@"
  fi
fi
if [[ $RATE_TEST == recover ]] && ! mkdir "$RATE_FIXTURE/first" 2>/dev/null; then
  exec "$FALLBACK_CURL" "$@"
fi
until [[ $1 == --dump-header ]]; do shift; done
case $RATE_TEST in
  recover|parallel) retry=1 ;;
  repeated) retry=0 ;;
  backoff) retry=20 ;;
  date) retry='Tue, 01 Jan 2097 00:00:00 GMT' ;;
esac
printf 'Retry-After: %s\r\n' "$retry" > "$2"
printf '429 0 0 0.250000'
CURL
  chmod +x "$RATE_FIXTURE/bin/curl"
  export PATH="$RATE_FIXTURE/bin:$PATH"
  args=(--package drupal/token --format json --profile --concurrency 1)
  RATE_TEST=recover scan 0 "${args[@]}"
  jq -e 'length == 1' "$tmp/out" >/dev/null
  grep -Fq 'Started 2 | Completed 2 | Interrupted 0 | Failed 1 | Retried 1' "$tmp/err"
  grep -Fq 'Operation graphql.project | Attempts 2' "$tmp/err"
  awk 'NR==1 {first=$1} END {exit !(NR == 2 && $1-first >= 1)}' "$RATE_FIXTURE/sent"
  for mode in repeated date; do
    : > "$RATE_FIXTURE/sent"
    RATE_TEST=$mode scan 1 "${args[@]}"
    if [[ $mode == repeated ]]; then expected=2; else expected=1; fi
    [[ $(wc -l < "$RATE_FIXTURE/sent") -eq $expected ]]
    grep -Fq 'Stopping further HTTP attempts' "$tmp/err"
  done

  # Both workers reach a limit before their successful responses. Resumed
  # transfers share a scan-wide budget, regardless of which worker retries.
  GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha,bereich/team/zeta RATE_TEST=parallel \
    scan 0 --package drupal/token --format json --profile --concurrency 2
  grep -Fq 'Started 4 | Completed 4 | Interrupted 0 | Failed 2 | Retried 2' "$tmp/err"
  awk 'NR==1 {first=$1} END {exit !(NR == 2 && $1-first >= 1)}' "$RATE_FIXTURE/resumed"

  # During a cooldown all HTTP work is already complete. Cancellation must
  # release the wait immediately and must not invent an interrupted transfer.
  : > "$RATE_FIXTURE/sent"
  : > "$tmp/int-err"
  RATE_TEST=backoff "$cli" scan "${args[@]}" > "$tmp/int-out" 2> "$tmp/int-err" &
  cli_pid=$!
  for ((i=0; i<200; i++)); do
    grep -Fq 'Pausing requests' "$tmp/int-err" && break
    sleep 0.05
  done
  grep -Fq 'Pausing requests' "$tmp/int-err"
  sleep 0.2
  kill -TERM "$cli_pid"
  for ((i=0; i<50; i++)); do kill -0 "$cli_pid" 2>/dev/null || break; sleep 0.05; done
  ! kill -0 "$cli_pid" 2>/dev/null || { kill -KILL "$cli_pid"; exit 1; }
  if wait "$cli_pid"; then exit 1; fi
  grep -Fq 'Started 1 | Completed 1 | Interrupted 0 | Failed 1 | Retried 0' "$tmp/int-err"
  [[ $(wc -l < "$RATE_FIXTURE/sent") -eq 1 ]]

  # Send a signal to the sequential CLI PID only. The waiting curl and its
  # nested helper must disappear, and the partial transfer stays measurable.
  RATE_TEST=interrupt "$cli" scan "${args[@]}" > "$tmp/int-out" 2> "$tmp/int-err" &
  cli_pid=$!
  for ((i=0; i<200; i++)); do
    [[ ! -s $RATE_FIXTURE/child ]] || break
    sleep 0.05
  done
  [[ -s $RATE_FIXTURE/child ]]
  kill -TERM "$cli_pid"
  exited=0
  wait "$cli_pid" || exited=$?
  [[ $exited != 0 && ! -s $tmp/int-out ]]
  grep -Fq 'Started 1 | Completed 0 | Interrupted 1' "$tmp/int-err"
  child=$(cat "$RATE_FIXTURE/child")
  for ((i=0; i<40; i++)); do
    kill -0 "$child" 2>/dev/null || break
    # In containers a child can await adoption by PID 1 after it has exited.
    if [[ -r /proc/$child/status ]]; then state=$(awk '/^State:/{print $2}' "/proc/$child/status" 2>/dev/null || :)
    else state=$(ps -o stat= -p "$child" 2>/dev/null || :); fi
    [[ $state != *Z* ]] || break
    sleep 0.05
  done
  if kill -0 "$child" 2>/dev/null; then [[ $state == *Z* ]]; fi
)
ok 'HTTP 429 backoff honours Retry-After and a signal to the CLI terminates a sequential request and its children'

(
  : > "$config"
  export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_PROJECTS=bereich/team/zeta
  export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN" ITOTADORI_SCENARIO=ok ITOTADORI_LANG=en
  unset GITLAB_GROUP ITOTADORI_VIEW ITOTADORI_STAGES ITOTADORI_PROJECT_INFO ITOTADORI_BUILDERS_FILE
  for mode in graphql rest; do
    export ITOTADORI_API_MODE=$mode ITOTADORI_CACHE_DIR="$tmp/profile-cache-$mode"
    scan 0 --cache --quiet --profile --package drupal/token --format json
    grep -Fq 'Persistent lookups | Hits 0 | Misses 1 | Hit rate 0.0%' "$tmp/err"
    cp "$tmp/out" "$tmp/profile-cold"
    scan 0 --cache --quiet --profile --package drupal/token --format json
    grep -Fq 'Persistent lookups | Hits 1 | Misses 0 | Hit rate 100.0%' "$tmp/err"
    cmp "$tmp/out" "$tmp/profile-cold"
  done
)
ok 'profile distinguishes actual disk lookups in cold and warm caches from reused branch results'
