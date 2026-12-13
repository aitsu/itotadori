#!/usr/bin/env bash
# Exercise the distributed profiles with two externally operated projects.
(
  unset ITOTADORI_API_MODE ITOTADORI_VERIFY_PROD ITOTADORI_BRANCHES ITOTADORI_OPTIONAL_BRANCHES
  unset ITOTADORI_PROJECT_INFO ITOTADORI_CACHE ITOTADORI_VIEW ITOTADORI_STAGES GITLAB_GROUP
  unset ITOTADORI_BUILDERS_FILE ITOTADORI_CLIENTS_FILE ITOTADORI_TEAM_MEMBERS_FILE
  export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN" GITLAB_URL=https://gitlab.example.org/gitlab
  export GITLAB_PROJECTS=./config/projects.json ITOTADORI_SCENARIO=history-page
  mkdir -p "$tmp/checkout/config"
  cp config/examples/*.json "$tmp/checkout/config/"
  cp .env.example "$config"
  for mode in rest graphql; do
    ITOTADORI_API_MODE=$mode scan 0 --view stages --stages PROD --package drupal/token --format json
    jq -e '. == []' "$tmp/out" >/dev/null
    grep -Fq 'PROD nicht konfiguriert | Projekte 2' "$tmp/err"
    [[ ! -s $ITOTADORI_REQUESTS ]]
  done
  # Both sites use deploy-ci. The legacy site has master and no CI branch.
  for mode in rest graphql; do
    ITOTADORI_API_MODE=$mode ITOTADORI_SCENARIO=mixed-main scan 0 --view all --stages CI,PROD --include-missing --format json --package drupal/token
    jq -e '
      def site($path): map(select(.source == $path));
      def branches: map(select(.kind == "branch") | [.name,.branch]) | sort;
      def ci: map(select(.kind == "stage") | [.name,.branch,.job,.job_id,.sha,.status]);
      (site("bereich/team/sub/tiefer/alpha") |
        branches == [["ci","ci"],["main","main"],["test","test"]]
        and ci == [["CI","ci","deploy-ci","50",("0"*39+"2"),"ok"]])
      and (site("bereich/team/zeta") |
        branches == [["main","master"],["test","test"]]
        and ci == [["CI","master","deploy-ci","55",("0"*39+"4"),"ok"]])' "$tmp/out" >/dev/null
    grep -Fq 'PROD nicht konfiguriert | Projekte 2' "$tmp/err"
  done
  if ruby -rpsych -rjson -e '' 2>/dev/null || python3 -c 'import yaml' 2>/dev/null; then
    cp config/examples/*.yml "$tmp/checkout/config/"
    GITLAB_PROJECTS=./config/projects.yml scan 0 --view stages --stages PROD --format json
    jq -e '. == []' "$tmp/out" >/dev/null
    grep -Fq 'PROD nicht konfiguriert | Projekte 2' "$tmp/err"
    [[ ! -s $ITOTADORI_REQUESTS ]]
    # Both projects exclude PROD, one through its profile, one with an explicit
    # project exception. Resolve an unquoted YAML null the same way as JSON null.
    cat > "$tmp/checkout/config/override.yml" <<'YAML'
stages:
  PROD: {source_branch: release, job: deploy-production}
profiles:
  EXTERNAL: {stages: {TEST: {source_branch: test, job: deploy-test}}}
projects:
  "Example City (City Portal)": {profile: EXTERNAL}
  "Example City (Intranet)": {stages: {PROD: null}}
YAML
    ITOTADORI_BUILDERS_FILE=./config/override.yml scan 0 --view stages --stages PROD --format json
    grep -Fq 'PROD nicht konfiguriert | Projekte 2' "$tmp/err"
    [[ ! -s $ITOTADORI_REQUESTS ]]
  fi
  # Inherit the shared stages for Intranet, disable REF and override the source
  # and job for PROD. City Portal keeps its EXTERNAL profile. The successful job is on the second page.
  jq '.projects["Example City (Intranet)"] = {stages:{PROD:{source_branch:"ref",job:"build-deploy-prod"}, REF:null}}' \
    config/examples/builders.json > "$tmp/checkout/config/builders.json"
  for mode in rest graphql; do
    ITOTADORI_API_MODE=$mode ITOTADORI_STAGES=TEST scan 0 --view stages --stages PROD --package drupal/token --format json
    jq -e 'length == 1 and (.[0] | .kind == "stage" and .name == "PROD" and .branch == "ref"
      and .last_attempt == "failed" and .sha == ("0"*39+"2") and .version == "1.16.0-beta1")' "$tmp/out" >/dev/null
    grep -Fq 'PROD nicht konfiguriert | Projekte 1' "$tmp/err"
    if [[ $mode == rest ]]; then
      ! grep -Eq 'repository/branches|projects/8/|%2Fzeta' "$ITOTADORI_REQUESTS" || exit 1
      grep -Fq 'jobs?per_page=100&page=2' "$ITOTADORI_REQUESTS"
    else
      [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 3 ]]
    fi
  done
  ITOTADORI_API_MODE=rest ITOTADORI_SCENARIO=history-denied scan 1 --view stages --stages PROD --package drupal/token --include-missing --format json
  jq -e 'length == 1 and (.[0] | .status == "unknown" and .sha == null)' "$tmp/out" >/dev/null
  grep -Fq 'PROD nicht konfiguriert | Projekte 1' "$tmp/err"
  # A separate fixture deliberately requests a missing CI branch at City Portal.
  jq 'del(.projects["Example City (City Portal)"].branches)
    | .projects["Example City (Intranet)"].profile = "EXTERNAL"
    | .projects["Example City (Intranet)"].stages = {TEST:{source_branch:"ref",job:"build-deploy-prod"}}' \
    config/examples/builders.json > "$tmp/checkout/config/builders.json"
  for mode in rest graphql; do
    ITOTADORI_API_MODE=$mode scan 1 --view all --branches ci,test --stages TEST --package drupal/token --include-missing --format json
    jq -e 'map(select(.source | endswith("/alpha"))) |
      map([.kind,.name,.version]) == [["branch","ci","1.16.0-beta1"],["branch","test",null],["stage","TEST","1.16.0-beta1"]]' "$tmp/out" >/dev/null
    ITOTADORI_API_MODE=$mode ITOTADORI_VIEW=branches scan 0 --branches test --package drupal/token --csv-only
    grep -Fq '"Branch";"test";"test"' "$tmp/out"
    if [[ $mode == rest ]]; then ! grep -Fq '/jobs?' "$ITOTADORI_REQUESTS" || exit 1; fi
  done
  jq '.projects["Example City (Intranet)"].profile="typo"' config/examples/builders.json > "$tmp/checkout/config/builders.json"
  scan 2 --view stages --stages PROD
  [[ ! -s $ITOTADORI_REQUESTS ]]
)
ok 'profile scans skip external PROD without requests, read deployed commits and filter branch and stage rows independently'

# Discover the group from GitLab, with only a shared builders file in .env.
(
  unset GITLAB_PROJECTS GITLAB_GROUP ITOTADORI_BUILDERS_FILE ITOTADORI_VIEW ITOTADORI_STAGES
  unset ITOTADORI_PROJECT_INFO ITOTADORI_CACHE ITOTADORI_VERIFY_PROD
  export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN" GITLAB_URL=https://gitlab.example.org/gitlab
  export ITOTADORI_SCENARIO=group-builders
  mkdir -p "$tmp/checkout/config"
  cat > "$config" <<'ENV'
GITLAB_GROUP=bereich/team
GITLAB_PROJECTS=
ITOTADORI_BUILDERS_FILE=./config/shared.json
ITOTADORI_VIEW=stages
ENV
  cat > "$tmp/checkout/config/shared.json" <<'JSON'
{
  "stages": {
    "Preview": {"source_branch":"develop","job":"publish-preview"},
    "Live": {"source_branch":"release","job":"publish-live"}
  },
  "projects": {"Example City (City Portal)": {"stages":{"Live":null}}}
}
JSON
  for mode in rest graphql; do
    ITOTADORI_API_MODE=$mode scan 0 --package drupal/token --format json
    jq -e 'length == 4 and (map(.source) | unique) == ["bereich/team/sub/tiefer/alpha","bereich/team/zeta"]
      and all(group_by(.source)[]; (map([.name,.branch,.job]) | sort) ==
        [["Live","release","publish-live"],["Preview","develop","publish-preview"]])
      and all(.[]; .kind == "stage" and .version == "1.16.0-beta1" and .sha == ("0"*39 + "2"))' "$tmp/out" >/dev/null
  done

  # Shared builders must preserve metadata used to filter discovered projects.
  ITOTADORI_API_MODE=rest ITOTADORI_PROJECT_INFO='[{"path":"zeta","client":"Example City"}]' \
    scan 0 --client 'Example City' --stages Live --package drupal/token --format json
  jq -e 'length == 1 and (.[0] | .source == "bereich/team/zeta" and .job == "publish-live")' "$tmp/out" >/dev/null

  # Environment overrides .env, including when a file is missing or malformed.
  printf '{"stages":{"Live":{"job":"publish-live"}}}\n' > "$tmp/checkout/config/invalid.json"
  for invalid in missing invalid; do
    ITOTADORI_BUILDERS_FILE="./config/$invalid.json" scan 2 --package drupal/token
    [[ ! -s $ITOTADORI_REQUESTS ]]
  done
  if ruby -rpsych -rjson -e '' 2>/dev/null || python3 -c 'import yaml' 2>/dev/null; then
    printf 'stages:\n  Produktion: {source_branch: release, job: [publish-old, publish-live]}\n' > "$tmp/checkout/config/shared.yml"
    ITOTADORI_API_MODE=rest ITOTADORI_BUILDERS_FILE=./config/shared.yml scan 0 --package drupal/token --format json
    jq -e 'length == 2 and all(.[]; .name == "Produktion" and .job == "publish-live")' "$tmp/out" >/dev/null
  fi
)
ok 'group discovery applies standalone shared stages and jobs across subgroups via REST and GraphQL'

# One ref can feed independent deployments. Resolve each job through both APIs.
(
  unset GITLAB_GROUP ITOTADORI_TEAM_MEMBERS_FILE ITOTADORI_CLIENTS_FILE
  : > "$config"
  export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN" GITLAB_URL=https://gitlab.example.org/gitlab
  export GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha ITOTADORI_BUILDERS_FILE=./config/shared.json
  export ITOTADORI_CACHE=false
  cat > "$tmp/checkout/config/shared.json" <<'JSON'
{"stages":{
  "REF":{"source_branch":"ref","job":"deploy-example-ref"},
  "PROD":{"source_branch":"ref","job":["deploy-example-prod","ship-old"]},
  "QA":{"source_branch":"ref","job":"deploy-example-qa"}
}}
JSON
  args=(--view stages --include-missing --format json --package drupal/webform)
  for mode in rest graphql; do
    for scenario in shared-history shared-retry; do
      ITOTADORI_API_MODE=$mode ITOTADORI_SCENARIO=$scenario scan 0 "${args[@]}" --stages REF,PROD,QA,EXTERNAL
      case $scenario in shared-retry) prod_job=22 ;; *) prod_job=13 ;; esac
      jq -e --arg job "$prod_job" '
        INDEX(.[]; .name) | keys == ["PROD","QA","REF"]
        and (.REF | .status == "ok" and .job == "deploy-example-ref" and .branch == "ref"
          and .version == "6.3.3" and .sha == ("c" + "3"*39))
        and (.PROD | .status == "ok" and .job == "deploy-example-prod" and .branch == "ref"
          and (.job_id | tostring) == $job and .version == "6.3.1" and .sha == ("a" + "1"*39))
        and (.QA | .status == "no_deployment" and .sha == null and .last_attempt == "manual")
      ' "$tmp/out" >/dev/null
      grep -Fq 'EXTERNAL nicht konfiguriert' "$tmp/err"
    done

    ITOTADORI_API_MODE=$mode ITOTADORI_SCENARIO=shared-missing scan 0 "${args[@]}" --stages REF,PROD --package drupal/absent
    jq -e 'any(.[]; .name == "PROD" and .package == "drupal/webform" and .status == "missing_lock")
      and any(.[]; .name == "REF" and .package == "drupal/absent" and .status == "missing_package")
      and any(.[]; .name == "REF" and .package == "drupal/webform" and .status == "ok")' "$tmp/out" >/dev/null

    ITOTADORI_API_MODE=$mode ITOTADORI_SCENARIO=shared-denied scan 1 "${args[@]}" --stages REF,PROD
    jq -e 'length == 2 and all(.[]; .status == "unknown" and .sha == null)' "$tmp/out" >/dev/null
    ITOTADORI_API_MODE=$mode ITOTADORI_SCENARIO=shared-history scan 0 "${args[@]}" --stages QA
    jq -e 'length == 1 and (.[0] | .status == "no_deployment" and .sha == null)' "$tmp/out" >/dev/null
    # Reading an empty stage stops after the two job pages (plus project ID on REST).
    if [[ $mode == rest ]]; then requests=3; else requests=2; fi
    [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq $requests ]]
  done
)
ok 'shared REF and PROD branch resolves separate job SHAs by completion time across pages on both APIs'

# Keep the job names and history fixed while migrating just one site's source branches.
(
  unset GITLAB_GROUP ITOTADORI_TEAM_MEMBERS_FILE ITOTADORI_CLIENTS_FILE
  : > "$config"
  export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN" GITLAB_URL=https://gitlab.example.org/gitlab
  export GITLAB_PROJECTS=./config/site.json ITOTADORI_SCENARIO=shared-migration ITOTADORI_CACHE=false
  dir="$tmp/checkout/config"
  cat > "$dir/site.json" <<'JSON'
{"projects":{"Example City (Intranet)":{"path":"bereich/team/sub/tiefer/alpha"}}}
JSON
  cat > "$dir/original.json" <<'JSON'
{"stages":{
  "CI":{"source_branch":"main","job":"deploy-example-ci"},
  "PROD":{"source_branch":"ref","job":"deploy-example-prod"}
}}
JSON
  jq '.projects["Example City (Intranet)"].stages = {CI:{source_branch:"ci"},PROD:{source_branch:"main"}}' \
    "$dir/original.json" > "$dir/migrated.json"
  jq '.profiles["EXTERNAL"].branches += ["ref","prod"] | del(.projects["Example City (City Portal)"])' \
    config/examples/builders.json > "$dir/external.json"

  for mode in rest graphql; do
    export ITOTADORI_API_MODE=$mode
    for model in original migrated; do
      ITOTADORI_BUILDERS_FILE="./config/$model.json" scan 0 --view stages --stages CI,PROD --include-missing --format json --package drupal/webform
      jq -e --arg model "$model" '
        INDEX(.[]; .name) | keys == ["CI","PROD"]
        and (.CI | .status == "ok" and .job == "deploy-example-ci" and
          (if $model == "original" then .branch == "main" and .sha == ("b"+"2"*39) and .version == "6.3.2"
           else .branch == "ci" and .sha == ("c"+"3"*39) and .version == "6.3.3" end))
        and (.PROD | .status == "ok" and .job == "deploy-example-prod" and
          (if $model == "original" then .branch == "ref" and .sha == ("a"+"1"*39) and .version == "6.3.1"
           else .branch == "main" and .sha == ("b"+"2"*39) and .version == "6.3.2" end))
      ' "$tmp/out" >/dev/null
    done

    # These branches remain in scope for branch scans, but have no local deployment.
    ITOTADORI_BUILDERS_FILE=./config/external.json scan 0 --view stages --stages REF,PROD --include-missing --format json --package drupal/webform
    jq -e '. == []' "$tmp/out" >/dev/null
    grep -Fq 'REF nicht konfiguriert | Projekte 1' "$tmp/err"
    grep -Fq 'PROD nicht konfiguriert | Projekte 1' "$tmp/err"
    [[ ! -s $ITOTADORI_REQUESTS ]]
  done
)
ok 'project migration switches CI and PROD branches while preserving job names, and EXTERNAL can scan ref/prod branches without their stages'

# shellcheck source=tests/object-reuse.sh
source tests/object-reuse.sh
