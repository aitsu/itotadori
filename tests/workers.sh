#!/usr/bin/env bash
# Drive the real CLI with timed synthetic transfers. The transport log acts
# as an independent witness for concurrency, without using the CLI counters.
(
  worker_test="$tmp/pool-test"
  mkdir -p "$worker_test/bin"
  export WORKER_EVENTS="$worker_test/events" WORKER_CURL="$PWD/tests/mock-bin/curl"
  export PATH="$worker_test/bin:$PATH"
  export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
  export GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha,bereich/team/zeta ITOTADORI_SCENARIO=ok
  export ITOTADORI_API_CONCURRENCY=1 ITOTADORI_CACHE=false
  unset GITLAB_GROUP ITOTADORI_BRANCHES ITOTADORI_VIEW ITOTADORI_STAGES ITOTADORI_BUILDERS_FILE ITOTADORI_VERIFY_PROD
  : > "$config"
  cat > "$worker_test/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -eu
printf 'start %d\n' "$$" >> "$WORKER_EVENTS"
trap 'printf "end %d\n" "$$" >> "$WORKER_EVENTS"' EXIT
if [[ -n ${FAULT_DIR:-} ]] && mkdir "$FAULT_DIR/claim" 2>/dev/null; then
  printf '%d\n' "$$" > "$FAULT_DIR/orphan"
  kill -KILL "$PPID"
  exec sleep 20
fi
sleep "${WORKER_DELAY:-0.15}" &
timer=$!
printf 'timer %d\n' "$timer" >> "$WORKER_EVENTS"
wait "$timer"
"$WORKER_CURL" "$@"
MOCK
  chmod +x "$worker_test/bin/curl"
  peak() {
    awk '$1=="start" {++n; if (n>max) max=n} $1=="end" {--n} END {if(n!=0) exit 1; print max}' "$WORKER_EVENTS"
  }
  for mode in rest graphql; do
    export ITOTADORI_API_MODE=$mode
    : > "$WORKER_EVENTS"
    scan 0 --concurrency 1 --package drupal/token --format json
    [[ $(peak) == 1 ]]
    grep -Fq 'Max. parallel 1' "$tmp/err"
    cp "$tmp/out" "$worker_test/serial"
    : > "$WORKER_EVENTS"
    scan 0 --concurrency 2 --package drupal/token --format json
    [[ $(peak) == 2 ]]
    grep -Fq 'Max. parallel 2' "$tmp/err"
    cmp "$worker_test/serial" "$tmp/out"
    # Preserve the remaining rows on access failures from individual workers.
    GITLAB_PROJECTS=bereich/team/gesperrt,bereich/team/zeta ITOTADORI_SCENARIO=denied scan 1 --concurrency 2 --package drupal/token --include-missing --format json
    jq -e 'length == 2 and any(.[]; .stages.MAIN.status == "unknown")' "$tmp/out" >/dev/null
    : > "$WORKER_EVENTS"
    scan 0 --concurrency 2 --group bereich/team --package drupal/token --format json
    [[ $(peak) == 2 ]]
    grep -Fq 'Max. parallel 2' "$tmp/err"
    jq -e 'any(.[]; .source == "bereich/team/sub/tiefer/alpha")' "$tmp/out" >/dev/null
  done

  (
    # Concurrent projects can publish the same verified immutable blob.
    export GITLAB_PROJECTS=bereich/team/site-01,bereich/team/site-02,bereich/team/site-03,bereich/team/site-04
    export ITOTADORI_API_MODE=graphql ITOTADORI_CACHE_DIR="$worker_test/cache"
    scan 0 --concurrency 4 --cache --package drupal/token --format json
    jq -e 'length == 4 and all(.[]; .stages.REF.version == "1.15.0")' "$tmp/out" >/dev/null
    blobs=("$ITOTADORI_CACHE_DIR"/blobs-v1/blob-*.lock)
    [[ ${#blobs[@]} == 1 ]]
    cmp tests/fixtures/composer.lock "${blobs[0]}"
    cp "$tmp/out" "$worker_test/cold"
    scan 0 --concurrency 4 --cache --package drupal/token --format json
    cmp "$worker_test/cold" "$tmp/out"
    grep -Fq 'Inhaltsabrufe 0' "$tmp/err"
  )

  assert_stopped() {
    local pid=$1 state
    if kill -0 "$pid" 2>/dev/null; then
      if [[ -r /proc/$pid/status ]]; then state=$(awk '/^State:/{print $2}' "/proc/$pid/status" 2>/dev/null || :)
      else state=$(ps -o stat= -p "$pid" 2>/dev/null || :); fi
      if [[ $state != *Z* ]] && kill -0 "$pid" 2>/dev/null; then
        printf 'Leaked worker process %s\n' "$pid" >&2
        return 1
      fi
    fi
  }

  # Simulate the worker shell dying alone. Its HTTP request must stop before
  # the scheduler reuses the slot. The report still accounts for every project.
  for model in legacy view; do
    mkdir "$worker_test/$model"
    if [[ $model == legacy ]]; then
      GITLAB_PROJECTS=bereich/team/site-01,bereich/team/site-02,bereich/team/site-03 FAULT_DIR="$worker_test/$model" \
        scan 1 --concurrency 2 --package drupal/token --include-missing --format json
      jq -e 'length == 3 and ([.[] | select(.stages.MAIN.status == "unknown")] | length == 1)' "$tmp/out" >/dev/null
      grep -Fq 'Projekte | Gesamt 3 | Vollständig 2 | Unvollständig 1' "$tmp/err"
    else
      cat > "$worker_test/stages.json" <<'JSON'
{"stages":{"REF":{"source_branch":"ref","job":"build-deploy-prod"}}}
JSON
      FAULT_DIR="$worker_test/$model" ITOTADORI_BUILDERS_FILE="$worker_test/stages.json" ITOTADORI_API_MODE=rest ITOTADORI_SCENARIO=history-page \
        scan 1 --view all --stages REF,EXTERNAL --branches main --concurrency 2 --package drupal/token --include-missing --format json
      jq -e 'length == 4 and (map(select(.status=="unknown")) | length==2 and all(.[]; .sha==null)
        and (map(.kind) | sort)==["branch","stage"])' "$tmp/out" >/dev/null
      grep -Fq 'EXTERNAL nicht konfiguriert | Projekte 2' "$tmp/err"
    fi
    grep -Fq 'Unterbrochen 1' "$tmp/err"
    assert_stopped "$(cat "$worker_test/$model/orphan")"
  done

  # Send signals to the CLI PID alone, as service managers and GUIs do.
  # The job-control launch lets a background CLI receive SIGINT on Bash 3.2.
  for signal in TERM INT; do
    : > "$WORKER_EVENTS"
    set -m
    WORKER_DELAY=20 "$cli" scan --concurrency 2 --package drupal/token --format json \
      > "$tmp/out" 2> "$tmp/err" &
    parent_pid=$!
    set +m
    for ((attempt=0; attempt<150; attempt++)); do
      [[ $(awk '$1=="timer" {++n} END {print n+0}' "$WORKER_EVENTS") -ge 2 ]] && break
      sleep 0.05
    done
    kill -s "$signal" "$parent_pid"
    if wait "$parent_pid"; then exit 1; fi
    grep -Fq 'Gestartet 2 | Abgeschlossen 0 | Unterbrochen 2' "$tmp/err"
    # Some systems briefly retain a reparented zombie before init reaps it.
    awk '$1=="timer" || $1=="start" {print $2}' "$WORKER_EVENTS" > "$worker_test/pids"
    [[ $(wc -l < "$worker_test/pids") -ge 4 ]]
    while IFS= read -r pid; do
      assert_stopped "$pid"
    done < "$worker_test/pids"
  done
)
ok 'bounded project workers retain deterministic and partial results, and stop active transports on TERM and INT'
