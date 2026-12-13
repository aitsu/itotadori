#!/usr/bin/env bash
# One catalog project inherits EXTERNAL. Filter its branches after resolving the profile.
(
  unset GITLAB_GROUP ITOTADORI_API_MODE ITOTADORI_VIEW ITOTADORI_STAGES ITOTADORI_BRANCH_FILTER
  unset ITOTADORI_BUILDERS_FILE ITOTADORI_CLIENTS_FILE ITOTADORI_TEAM_MEMBERS_FILE
  export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
  export GITLAB_PROJECTS=./config/filter-projects.json ITOTADORI_SCENARIO=ok
  mkdir -p "$tmp/checkout/config"
  cat > "$tmp/checkout/config/filter-projects.json" <<'JSON'
{"files":{"builders":"filter-builders.json"},"projects":{"Example City (Portal)":{"path":"bereich/team/sub/tiefer/alpha"}}}
JSON
  cat > "$tmp/checkout/config/filter-builders.json" <<'JSON'
{"profiles":{"EXTERNAL":{"branches":["main","ci","test"],"stages":{"TEST":{"source_branch":"test","job":"deploy-test"}}}},
 "projects":{"Example City (Portal)":{"profile":"EXTERNAL"}}}
JSON
  cat > "$config" <<'ENV'
ITOTADORI_BRANCH_FILTER=main,test,ref
ITOTADORI_STAGES=PROD
ENV
  opts=(--package drupal/token --include-missing --format json)
  for mode in graphql rest; do
    ITOTADORI_API_MODE=$mode scan 0 "${opts[@]}"
    jq -e 'map([.kind,.name]) == [["branch","main"],["branch","test"]]' "$tmp/out" >/dev/null
    grep -Fq 'PROD nicht konfiguriert | Projekte 1' "$tmp/err"
  done
  ITOTADORI_BRANCH_FILTER=ci scan 0 "${opts[@]}"
  jq -e 'map(.name) == ["ci"]' "$tmp/out" >/dev/null
  ITOTADORI_BRANCH_FILTER=ci scan 0 --branches test "${opts[@]}"
  jq -e 'map(.name) == ["test"]' "$tmp/out" >/dev/null
  ITOTADORI_STAGES='' scan 0 "${opts[@]}"
  jq -e 'map([.kind,.name]) == [["branch","main"],["branch","test"]]' "$tmp/out" >/dev/null
  scan 0 --view stages "${opts[@]}"
  [[ ! -s $ITOTADORI_REQUESTS ]]
  jq -e '. == []' "$tmp/out" >/dev/null
  ITOTADORI_BRANCH_FILTER=test,test scan 2 "${opts[@]}"
  [[ ! -s $ITOTADORI_REQUESTS ]]
  scan 0 --file "$fixture" --format json
  [[ ! -s $ITOTADORI_REQUESTS ]]
)
ok 'branch filter defaults intersect project profiles and respect environment, CLI, stage-only and offline scans'
