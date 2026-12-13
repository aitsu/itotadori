#!/usr/bin/env bash
# Exercise the real config reader, filtered scan plans and stderr-only progress.
(
  unset GITLAB_GROUP ITOTADORI_API_CONCURRENCY ITOTADORI_PROJECT_INFO
  export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN" GITLAB_URL=https://gitlab.example.org/gitlab
  export GITLAB_PROJECTS=./config/projects.json ITOTADORI_SCENARIO=ok ITOTADORI_API_MODE=rest
  export ITOTADORI_BUILDERS_FILE=./config/builders.json ITOTADORI_CACHE=false
  cp config/examples/*.json "$tmp/checkout/config/"
  printf 'ITOTADORI_API_CONCURRENCY=2\n' > "$config"
  args=(--view stages --stages PROD --format json --include-missing --package drupal/token)

  scan 0 "${args[@]}"
  grep -Fq 'Scanplan | Projekte 2 | Branches 0 | Stages 0 | Anfragelimit 2' "$tmp/err"
  jq -e '. == []' "$tmp/out" >/dev/null
  [[ ! -s $ITOTADORI_REQUESTS ]]

  ITOTADORI_API_CONCURRENCY=4 run_itotadori 0 --lang en scan "${args[@]}"
  grep -Fq 'Scan plan | Projects 2 | Branches 0 | Stages 0 | Request limit 4' "$tmp/err"
  ITOTADORI_API_CONCURRENCY=4 run_itotadori 0 --lang en scan --concurrency 1 "${args[@]}"
  grep -Fq 'Request limit 1' "$tmp/err"
  grep -Fq 'Starting project 2/2' "$tmp/err"

  scan 0 --profile --quiet "${args[@]}"
  jq -e '. == []' "$tmp/out" >/dev/null
  if grep -Eq 'Scanplan|Starte Projekt' "$tmp/err"; then exit 1; fi
  grep -Fq 'PROD nicht konfiguriert' "$tmp/err"
  for bad in 0 9 -1 01 1.5 abc; do
    run_itotadori 2 --lang en scan --concurrency "$bad" "${args[@]}"
    grep -Fq 'integer from 1 to 8' "$tmp/err"
    [[ ! -s $ITOTADORI_REQUESTS ]]
  done
  run_itotadori 2 scan --file "$fixture" --profile
  ITOTADORI_API_CONCURRENCY=not-used scan 0 --file "$fixture" --format json
  [[ ! -s $ITOTADORI_REQUESTS ]]
)
ok 'concurrency precedence and localized progress reflect the effective filtered plans, without changing JSON or offline scans'
