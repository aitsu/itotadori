#!/usr/bin/env bash
# One explicit catalog path, no group, and an isolated socket-free GitLab.
(
  export ITOTADORI_CACHE_DIR="$tmp/download-cache" GITLAB_GROUP=''
  export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
  export GITLAB_PROJECTS=./config/download-projects.json ITOTADORI_API_MODE=auto
  unset ITOTADORI_BRANCHES ITOTADORI_BUILDERS_FILE ITOTADORI_VIEW ITOTADORI_VERIFY_PROD
  unset ITOTADORI_GREP_MAX_FILE_BYTES ITOTADORI_GREP_MAX_TOTAL_BYTES ITOTADORI_PROJECT_INFO
  unset ITOTADORI_TEAM_MEMBERS_FILE ITOTADORI_CLIENTS_FILE ITOTADORI_BRANCH_FILTER ITOTADORI_STAGES
  : > "$config"
  mkdir -p "$tmp/checkout/config"
  printf '%s\n' '{"projects":{"Example (Portal)":{"path":"bereich/team/zeta"}}}' > "$tmp/checkout/config/download-projects.json"
  export ITOTADORI_SCENARIO=ok
  scan 0 --download --package drupal/token --format json
  cp "$tmp/out" "$tmp/download-scan"
  [[ -s $ITOTADORI_REQUESTS ]]
  store="$ITOTADORI_CACHE_DIR/downloads/gitlab.example.org%2Fgitlab/bereich/team/zeta"
  sha=$(jq -er '.branches.main' "$store/stand-scan.json")
  [[ ${#sha} == 40 && -s $store/commits/$sha/dateien/composer.lock ]]
  GITLAB_TOKEN='' scan 0 --download --package drupal/token --format json
  cmp "$tmp/out" "$tmp/download-scan"
  [[ ! -s $ITOTADORI_REQUESTS ]]
  scan 0 --download --package drupal/unlisted --include-missing --format json
  jq -e 'length > 0 and all(.[]; .package=="drupal/unlisted")' "$tmp/out" >/dev/null
  [[ ! -s $ITOTADORI_REQUESTS ]]
  scan 0 --refresh --package drupal/token --format json
  [[ -s $ITOTADORI_REQUESTS ]]
  if grep -Fq 'composer.lock/raw' "$ITOTADORI_REQUESTS"; then exit 1; fi

  export ITOTADORI_SCENARIO=grep-ok
  args=(--name '*.css,*.scss,*.twig' --path web/themes --format json)
  run_itotadori 0 grep --download --text fonts.googleapis.com "${args[@]}"
  cp "$tmp/out" "$tmp/download-search"
  run_itotadori 0 grep --download --text absent "${args[@]}"
  jq -e 'length==0' "$tmp/out" >/dev/null
  [[ ! -s $ITOTADORI_REQUESTS ]]
  run_itotadori 0 find --download --path web/themes --name '*.css' --format json
  jq -e 'length>0' "$tmp/out" >/dev/null
  [[ ! -s $ITOTADORI_REQUESTS ]]
  ITOTADORI_SCENARIO=grep-denied run_itotadori 1 grep --refresh --text fonts.googleapis.com "${args[@]}"
  grep -Fq '403' "$tmp/err"
  run_itotadori 1 grep --refresh --text fonts.googleapis.com "${args[@]}" --max-total-bytes 1
  run_itotadori 0 grep --download --text fonts.googleapis.com "${args[@]}"
  cmp "$tmp/out" "$tmp/download-search"
  [[ ! -s $ITOTADORI_REQUESTS ]]
  run_itotadori 1 find --download --name '*.css' --format json
  grep -Fq 'Im lokalen Stand fehlt' "$tmp/err"
  [[ ! -s $ITOTADORI_REQUESTS ]]
  run_itotadori 0 find --download --path web/themes/nested --name '*.css' --format json
  [[ ! -s $ITOTADORI_REQUESTS ]]

  cp config/examples/*.json "$tmp/checkout/config/"
  export GITLAB_PROJECTS=./config/projects.json ITOTADORI_SCENARIO=mixed-main
  args=(--view all --stages CI,PROD --include-missing --format json --package drupal/token --concurrency 2)
  scan 0 --refresh "${args[@]}"
  cp "$tmp/out" "$tmp/download-stages"
  jq -e 'any(.[]; .kind=="stage" and .job_id=="50" and .sha==("0"*39 + "2"))' "$tmp/out" >/dev/null
  scan 0 --download "${args[@]}"
  cmp "$tmp/out" "$tmp/download-stages"
  [[ ! -s $ITOTADORI_REQUESTS ]]

)
ok 'download re-evaluates locks offline and refresh reuses full-commit files'
ok 'search snapshot supports new queries and survives a partial refresh'
ok 'missing tree coverage is explicit and narrower directories use the captured tree'
ok 'parallel catalog scans replay the full successful deployment commit and job evidence'
