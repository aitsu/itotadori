#!/usr/bin/env bash
(
  unset GITLAB_GROUP ITOTADORI_TEAM_MEMBERS_FILE ITOTADORI_CLIENTS_FILE
  : > "$config"
  export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN" GITLAB_URL=https://gitlab.example.org/gitlab
  export GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha ITOTADORI_BUILDERS_FILE=./config/release.json
  export ITOTADORI_CACHE=false ITOTADORI_API_MODE=graphql
  mkdir -p "$tmp/checkout/config"
  cat > "$tmp/checkout/config/release.json" <<'JSON'
{"stages":{"PROD":{"source_branch":"ref","job":["ship-new","ship-old","ship-old"]}}}
JSON
  for scenario in shared-long shared-long-error shared-long-legacy; do
    ITOTADORI_SCENARIO=$scenario scan 0 --view stages --stages PROD --package drupal/webform --format json --profile
    jq -e 'length==1 and (.[0] | .job=="ship-old" and .job_id=="21" and
      .status=="ok" and .last_attempt=="manual" and .version=="6.3.1" and .sha==("a"+"1"*39))' "$tmp/out" >/dev/null
    if [[ $scenario == shared-long ]]; then expected=1; else expected=12; fi
    grep -Eq "Operation graphql.job-history .*Versuche $expected " "$tmp/err"
    if [[ $scenario == shared-long-legacy ]]; then probes=1; else probes=4; fi
    grep -Eq "Operation graphql.ref-history .*Versuche $probes " "$tmp/err"
  done
)
ok 'sparse release history uses five history requests and preserves late deployments across job renames, child pipelines, pagination and fallback'
