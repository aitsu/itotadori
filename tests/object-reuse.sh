#!/usr/bin/env bash
# The history fixture has two branch commits and two stages on the first one.
# Its second jobs page is required even if one of the branches matches the job.
(
  unset GITLAB_GROUP ITOTADORI_TEAM_MEMBERS_FILE ITOTADORI_CLIENTS_FILE
  : > "$config"
  export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN" GITLAB_URL=https://gitlab.example.org/gitlab
  export GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha ITOTADORI_BRANCHES=ci,test
  export ITOTADORI_BUILDERS_FILE=./config/reuse.json ITOTADORI_SCENARIO=history-page
  cat > "$tmp/checkout/config/reuse.json" <<'JSON'
{"stages":{"REF":{"source_branch":"ref","job":"build-deploy-prod"},"PROD":{"source_branch":"ref","job":"build-deploy-prod"}}}
JSON
  args=(--view all --package drupal/token --include-missing --format json)
  ITOTADORI_API_MODE=rest scan 0 --no-cache "${args[@]}"
  [[ $(grep -c '/files/composer.lock/raw' "$ITOTADORI_REQUESTS") -eq 2 ]]
  cp "$tmp/out" "$tmp/pinned-results"
  ITOTADORI_API_MODE=graphql scan 0 --no-cache "${args[@]}"
  cmp "$tmp/pinned-results" "$tmp/out"
  [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 4 ]]
  export ITOTADORI_CACHE_DIR="$tmp/view-cache"
  ITOTADORI_API_MODE=graphql scan 0 --cache "${args[@]}"
  ITOTADORI_API_MODE=graphql scan 0 --cache "${args[@]}"
  cmp "$tmp/pinned-results" "$tmp/out"
  [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 3 ]]
  grep -Fq 'Inhaltsabrufe 0' "$tmp/err"

  # Three different project commits contain the same lock. The mock rejects
  # repeat content aliases. Both cold and warm runs still verify authorization.
  export GITLAB_PROJECTS=bereich/team/zeta ITOTADORI_BRANCHES=main,test,ref ITOTADORI_API_MODE=graphql
  ITOTADORI_SCENARIO=view-duplicate scan 0 --no-cache --view branches --package drupal/token --format json
  jq -e 'length == 3 and all(.[]; .version=="1.16.0-beta1")' "$tmp/out" >/dev/null
  [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 3 ]]
  ITOTADORI_SCENARIO=view-denied scan 1 --cache --view branches --package drupal/token --include-missing --format json
  jq -e 'any(.[]; .name=="main" and .status=="unknown") and any(.[]; .name=="ref" and .status=="ok")' "$tmp/out" >/dev/null
  # The same bytes occur at three different commits. Profiling identifies
  # content rather than counting three unique locks, even on a raw-only path.
  unset ITOTADORI_BUILDERS_FILE ITOTADORI_BRANCHES
  export ITOTADORI_SCENARIO=ok GITLAB_PROJECTS=bereich/team/zeta
  for mode in graphql rest; do
    ITOTADORI_API_MODE=$mode scan 0 --no-cache --package drupal/token --format json
    baseline=$(wc -l < "$ITOTADORI_REQUESTS")
    cp "$tmp/out" "$tmp/direct-output"
    ITOTADORI_API_MODE=$mode scan 0 --lang en --profile --no-cache --package drupal/token --format json
    [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq $baseline ]]
    cmp "$tmp/direct-output" "$tmp/out"
    grep -Fq 'Unique lock identities 1 | Unique downloaded locks 1' "$tmp/err"
    grep -Fq 'Reused package inventories 2' "$tmp/err"
  done

  export ITOTADORI_BRANCHES=ci ITOTADORI_BUILDERS_FILE=./config/reuse.json GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha
  ITOTADORI_SCENARIO=view-job-denied scan 1 --no-cache --view all --stages PROD --include-missing --package drupal/token --format json
  jq -e 'any(.[]; .name=="ci" and .status=="ok") and any(.[]; .name=="PROD" and .status=="unknown")' "$tmp/out" >/dev/null

  # A proxy can accept object metadata but reject the larger raw payload.
  # Retry that batch only, also in strict GraphQL mode.
  export ITOTADORI_BRANCHES=ci,test
  for mode in graphql auto; do
    for limit in view-raw-limit view-raw-complexity; do
      ITOTADORI_SCENARIO=$limit ITOTADORI_API_MODE=$mode scan 0 --no-cache --view branches --include-missing --package drupal/token --format json
      jq -e 'length==2 and all(.[]; .sha != null and .status!="unknown")' "$tmp/out" >/dev/null
      [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 5 && $(grep -c '/api/graphql' "$ITOTADORI_REQUESTS") -eq 5 ]]
    done
  done

  # Only job history uses REST on an instance lacking the GraphQL job fields.
  # Its independent branch and immutable lock queries stay available.
  export GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha,bereich/team/zeta ITOTADORI_BRANCHES=main
  ITOTADORI_SCENARIO=view-no-job-fields ITOTADORI_API_MODE=auto scan 0 --no-cache --view all --stages PROD --include-missing --package drupal/token --format json
  jq -e 'length==4 and all(.[];.status!="unknown")' "$tmp/out" >/dev/null
  [[ $(grep -c '/jobs?' "$ITOTADORI_REQUESTS") -eq 2 ]]
  [[ $(grep -c '/api/graphql' "$ITOTADORI_REQUESTS") -ge 5 ]]
  if grep -Fq 'repository/' "$ITOTADORI_REQUESTS"; then exit 1; fi

  # A known HTTP 405 applies to this run's one endpoint, across workers.
  # The first wave can probe concurrently, subsequent workers must skip it.
  export GITLAB_PROJECTS=bereich/team/site-01,bereich/team/site-02,bereich/team/site-03,bereich/team/site-04
  ITOTADORI_SCENARIO=endpoint-disabled ITOTADORI_API_MODE=auto scan 0 --concurrency 2 --no-cache --view branches --package drupal/token --include-missing --format json
  jq -e 'length==4 and all(.[]; .status=="ok")' "$tmp/out" >/dev/null
  probes=$(grep -c '/api/graphql' "$ITOTADORI_REQUESTS")
  (( probes >= 1 && probes <= 2 ))
  (
    unset GITLAB_PROJECTS
    GITLAB_GROUP=bereich/team ITOTADORI_SCENARIO=endpoint-disabled ITOTADORI_API_MODE=auto scan 0 --concurrency 2 --no-cache --view branches --package drupal/token --include-missing --format json
    [[ $(grep -c '/api/graphql' "$ITOTADORI_REQUESTS") -eq 1 ]]
    jq -e 'length==4 and any(.[]; .status=="ok")' "$tmp/out" >/dev/null
  )

  # Simulate several simultaneous authorized metadata responses followed by
  # one slow content transfer. Each project must receive its own output rows.
  export ITOTADORI_BRANCHES=main,test,ref GITLAB_PROJECTS=bereich/team/site-01,bereich/team/site-02,bereich/team/site-03,bereich/team/site-04
  mkdir "$tmp/slow-blob"
  cat > "$tmp/slow-blob/curl" <<'MOCK'
#!/usr/bin/env bash
for arg in "$@"; do
  if [[ $arg == @*/request ]] && grep -q 'query ItotadoriBlobs(' "${arg#@}"; then
    sleep 0.3
    if [[ -n ${FAIL_FIRST_BLOB:-} ]] && mkdir "$FAIL_FIRST_BLOB" 2>/dev/null; then export ITOTADORI_SCENARIO=auth; fi
  fi
done
exec "$ITOTADORI_FIXTURES/../mock-bin/curl" "$@"
MOCK
  chmod +x "$tmp/slow-blob/curl"
  PATH="$tmp/slow-blob:$PATH" ITOTADORI_SCENARIO=view-duplicate scan 0 --concurrency 4 --no-cache --view branches --package drupal/token --include-missing --format json
  jq -e 'length==12 and all(.[]; .status=="ok")' "$tmp/out" >/dev/null
  [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 9 ]]

  # Metadata authorization does not turn a failed payload into a shared result.
  # A waiting worker retries its own project, independently of the failed one.
  FAIL_FIRST_BLOB="$tmp/owner-denied" PATH="$tmp/slow-blob:$PATH" ITOTADORI_SCENARIO=view-duplicate \
    scan 1 --concurrency 4 --no-cache --view branches --package drupal/token --include-missing --format json
  jq -e 'map(select(.status=="ok"))|length==9' "$tmp/out" >/dev/null
  jq -e 'map(select(.status=="unknown"))|length==3' "$tmp/out" >/dev/null
  [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 10 ]]

)
ok 'profile scans pin commits, batch distinct misses, reuse branch and stage locks and recheck permission on warm reads'
