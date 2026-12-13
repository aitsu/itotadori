#!/usr/bin/env bash
# Exercise the public CLI from a different directory using the shipped examples.
unset GITLAB_PROJECTS GITLAB_GROUP GITLAB_TOKEN ITOTADORI_PROJECT_INFO ITOTADORI_PROD_JOB ITOTADORI_PROD_ENVIRONMENT
unset ITOTADORI_VERIFY_PROD ITOTADORI_CACHE ITOTADORI_CACHE_DIR
mkdir -p "$tmp/checkout/config"
cp config/examples/*.json "$tmp/checkout/config/"
cp tests/fixtures/legacy-builders.json "$tmp/checkout/config/builders.json"
printf 'GITLAB_PROJECTS=./config/projects.json\n' > "$config"
run_itotadori 0 projects --client 'Example City' --developer 'Sam West' --format json
jq -e 'length == 2 and all(.[].project_info; has("order") | not)
  and .[1].project_info.client_contact == "Online-Redaktion"
  and .[1].project_info.project_key == "Example City (City Portal)"
  and .[1].project_info.developers == ["Ada Nord","Sam West"]' "$tmp/out" >/dev/null
[[ ! -s $ITOTADORI_REQUESTS ]]
GITLAB_PROJECTS=config/projects.json run_itotadori 0 projects --client 'Example City' --format json
jq -e 'length == 2' "$tmp/out" >/dev/null
ok 'JSON joins the four files by project key, resolves shared people and clients, and filters offline'

jq '.projects["Example City (Intranet)"] = {order:"Legacy data"}' config/examples/clients.json > "$tmp/legacy-clients.json"
ITOTADORI_CLIENTS_FILE="$tmp/legacy-clients.json" run_itotadori 0 projects --format json
jq -e 'length == 2 and all(.[].project_info; (has("order") | not) and .client_contact == "Online-Redaktion")' "$tmp/out" >/dev/null
ITOTADORI_CLIENTS_FILE="$tmp/legacy-clients.json" run_itotadori 0 projects
if grep -Eq 'Auftrag|Legacy data' "$tmp/out"; then exit 1; fi
ok 'legacy client catalogs keep contacts while omitting orders in JSON and tables'

export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_GROUP=bereich/team GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
export ITOTADORI_VERIFY_PROD=true ITOTADORI_API_MODE
for ITOTADORI_API_MODE in rest graphql; do
  for ITOTADORI_SCENARIO in prod-alias prod-intranet; do
    ITOTADORI_CLIENTS_FILE="$tmp/legacy-clients.json" scan 0 --package drupal/token --format json --with-project-info
    jq -e --arg scenario "$ITOTADORI_SCENARIO" 'length == 2
      and .[0].project_info.project_key == "Example City (Intranet)"
      and all(.[].project_info; has("order") | not)
      and ([.[].stages.PROD | (.same_as // .reason)] ==
        (if $scenario == "prod-alias" then ["no_job","REF"] else ["REF","no_job"] end))' "$tmp/out" >/dev/null
  done
  ITOTADORI_SCENARIO=prod-alias run_itotadori 0 doctor --project zeta
  grep -Eq '^PROD +wie REF$' "$tmp/out"
  grep -Eq '^Konfigurierter Job +deploy-production$' "$tmp/out"
  grep -Eq '^Letzter erfolgreicher Job +aktueller Commit$' "$tmp/out"
  ITOTADORI_SCENARIO=prod-intranet run_itotadori 0 doctor --project bereich/team/sub/tiefer/alpha
  grep -Eq '^Konfigurierter Job +deploy-intranet-production$' "$tmp/out"
  grep -Eq '^PROD +wie REF$' "$tmp/out"
  jq '.jobs += ["release-alternate"]' tests/fixtures/legacy-builders.json > "$tmp/multiple-jobs.json"
  ITOTADORI_BUILDERS_FILE="$tmp/multiple-jobs.json" ITOTADORI_SCENARIO=prod-ambiguous scan 0 --package drupal/token --format json
  jq -e '.[1].stages.PROD == {status:"unknown",reason:"ambiguous_job"}' "$tmp/out" >/dev/null
  ITOTADORI_PROD_ENVIRONMENT=production ITOTADORI_SCENARIO=prod-alias run_itotadori 0 doctor --project zeta
  grep -Eq '^PROD +wie REF$' "$tmp/out"
  ITOTADORI_PROD_JOB='' ITOTADORI_SCENARIO=prod-alias scan 0 --client 'Example City' --priority hoch --package drupal/token --format json
  jq -e 'length == 1 and .[0].stages.PROD.same_as == "REF"' "$tmp/out" >/dev/null
  ITOTADORI_SCENARIO=find-shared run_itotadori 0 find --name open_sans.ttf --developer 'Ada Nord' --format json
  jq -e 'length > 0 and all(.[]; .source == "bereich/team/zeta")' "$tmp/out" >/dev/null
  ITOTADORI_SCENARIO=prod-intranet scan 0 --group bereich/team --client 'Example City' --package drupal/token --format json
  jq -e 'length == 2 and .[0].stages.PROD.same_as == "REF" and .[1].stages.PROD.reason == "no_job"' "$tmp/out" >/dev/null
  GITLAB_PROJECTS=zeta ITOTADORI_SCENARIO=ok scan 0 --package drupal/token --format json
  jq -e '.[0].stages.PROD.same_as == "REF"' "$tmp/out" >/dev/null
  ok "$ITOTADORI_API_MODE handles the default job, keyed overrides, ambiguity, environments and doctor history"
done

json="$tmp/checkout/config"
# Use a manifest without files and paths relative to the checkout, not the current directory.
mkdir -p "$tmp/checkout/catalog data"
jq 'del(.files)' "$json/projects.json" > "$json/standalone.json"
sed 's/Ada Nord/Ada Lokal/g' "$json/team_members.json" > "$tmp/checkout/catalog data/team.json"
sed 's/Online-Redaktion/Kundenservice/g' "$json/clients.json" > "$tmp/checkout/catalog data/clients.json"
printf '{"jobs":["deploy-production"]}\n' > "$tmp/checkout/catalog data/jobs.json"
cat > "$config" <<CONFIG
GITLAB_PROJECTS=./config/standalone.json
ITOTADORI_TEAM_MEMBERS_FILE="./catalog data/team.json"
ITOTADORI_CLIENTS_FILE="./catalog data/clients.json"
ITOTADORI_BUILDERS_FILE="$tmp/checkout/catalog data/jobs.json"
CONFIG
run_itotadori 0 projects --developer 'Ada Lokal' --format json
jq -e 'length == 1 and .[0].project_info.client_contact == "Kundenservice"' "$tmp/out" >/dev/null
[[ ! -s $ITOTADORI_REQUESTS ]]
ITOTADORI_SCENARIO=prod-alias run_itotadori 0 doctor --project bereich/team/sub/tiefer/alpha
grep -Eq '^Konfigurierter Job +deploy-production$' "$tmp/out"
grep -Eq '^PROD +wie REF$' "$tmp/out"
ok 'four .env paths load separate JSON files without a files section'

(
  export ITOTADORI_CLIENTS_FILE=./missing-clients.json
  ITOTADORI_CLIENTS_FILE=./config/clients.json run_itotadori 0 projects --developer 'Ada Lokal' --format json
  jq -e 'length == 1 and .[0].project_info.client_contact == "Online-Redaktion"' "$tmp/out" >/dev/null
  run_itotadori 2 scan --package drupal/token
  grep -Fq 'missing-clients.json' "$tmp/err"
  [[ ! -s $ITOTADORI_REQUESTS ]]
)
ITOTADORI_TEAM_MEMBERS_FILE=./config/team_members.json run_itotadori 0 projects --developer 'Ada Nord' --format json
jq -e 'length == 1 and .[0].project_info.client_contact == "Kundenservice"' "$tmp/out" >/dev/null
ITOTADORI_BUILDERS_FILE=./config/builders.json ITOTADORI_SCENARIO=prod-intranet run_itotadori 0 doctor --project bereich/team/sub/tiefer/alpha
grep -Eq '^Konfigurierter Job +deploy-intranet-production$' "$tmp/out"
grep -Eq '^PROD +wie REF$' "$tmp/out"
run_itotadori 0 projects --developer 'Ada Lokal' --format json
jq -e 'length == 1 and .[0].project_info.client_contact == "Kundenservice"' "$tmp/out" >/dev/null
ok 'each one-run override wins independently and expires after the command'

GITLAB_PROJECTS=./config/projects.json run_itotadori 0 projects --developer 'Ada Lokal' --format json
jq -e 'length == 1 and .[0].project_info.client_contact == "Kundenservice"' "$tmp/out" >/dev/null
GITLAB_PROJECTS=./config/projects.json ITOTADORI_CLIENTS_FILE='' run_itotadori 0 projects --developer 'Ada Lokal' --format json
jq -e 'length == 1 and .[0].project_info.client_contact == "Online-Redaktion"' "$tmp/out" >/dev/null
GITLAB_PROJECTS=zeta ITOTADORI_CLIENTS_FILE=./missing-clients.json run_itotadori 0 projects --format json
jq -e 'length == 1 and .[0].source == "bereich/team/zeta"' "$tmp/out" >/dev/null
ok 'manifest entries serve as per-file fallbacks and inline project lists do not load JSON'

printf 'GITLAB_PROJECTS=./config/projects.json\n' > "$config"
printf '{"projects":{}}\n' > "$json/empty.json"
GITLAB_PROJECTS=./config/empty.json scan 0 --package drupal/token --format json
[[ $(cat "$tmp/out") == '[]' && ! -s $ITOTADORI_REQUESTS ]]
for invalid in unknown_key duplicate_key unknown_member duplicate_path missing_file broken_json wrong_type multi_doc; do
  cp config/examples/*.json "$json/"
  case $invalid in
    unknown_key) printf '{"projects":{"Example City (Typo)":{"jobs":["deploy"]}}}\n' > "$json/builders.json" ;;
    duplicate_key) printf '{"projects":{"Example City (Intranet)":{"jobs":["a"]},"Example City (Intranet)":{"jobs":["b"]}}}\n' > "$json/builders.json" ;;
    unknown_member) printf '{"projects":{"Example City (Intranet)":{"team_lead":"nobody"}}}\n' > "$json/team_members.json" ;;
    duplicate_path) printf '{"projects":{"A (A)":{"path":"team/a"},"A (B)":{"path":"team/a.git"}}}\n' > "$json/projects.json" ;;
    missing_file) mv "$json/clients.json" "$json/moved.json" ;;
    broken_json) printf '{"clients":' > "$json/clients.json" ;;
    wrong_type) printf '{"members":{"a":42}}' > "$json/team_members.json" ;;
    multi_doc) printf '{} {}' > "$json/builders.json" ;;
  esac
  run_itotadori 2 scan --package drupal/token
  grep -iq 'katalog' "$tmp/err"
  [[ ! -s $ITOTADORI_REQUESTS ]]
done
scan 0 --file "$fixture" --package drupal/token --format json
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'invalid JSON, catalog references, field types and duplicate keys or paths fail before GitLab'

cp config/examples/*.json "$json/"
cp tests/fixtures/legacy-builders.json "$json/builders.json"
# Trap accidental parser invocations even if the host has both interpreters.
mkdir "$tmp/no-yaml"
for interpreter in ruby python3; do
  printf '#!/bin/sh\ntouch "$ITOTADORI_PARSER_CALLED"\nexit 1\n' > "$tmp/no-yaml/$interpreter"
  chmod +x "$tmp/no-yaml/$interpreter"
done
export ITOTADORI_PARSER_CALLED="$tmp/parser-called"
PATH="$tmp/no-yaml:$PATH" run_itotadori 0 projects --client 'Example City' --format json
jq -e 'length == 2' "$tmp/out" >/dev/null
PATH="$tmp/no-yaml:$PATH" ITOTADORI_SCENARIO=prod-intranet scan 0 --package drupal/token --format json
jq -e '.[0].stages.PROD.same_as == "REF"' "$tmp/out" >/dev/null
[[ ! -e $ITOTADORI_PARSER_CALLED ]]
GITLAB_PROJECTS=team/site.json run_itotadori 0 projects --format json
jq -e 'length == 1 and .[0].source == "team/site.json"' "$tmp/out" >/dev/null
ok 'JSON projects and GitLab scans run without YAML dependencies and retain dotted repository paths'

cp config/examples/builders.json "$json/builders.json"
yaml="$tmp/checkout/config/migration"
mkdir -p "$yaml"
cp config/examples/*.yml "$yaml/"
if ruby -rpsych -rjson -e '' 2>/dev/null || python3 -c 'import yaml' 2>/dev/null; then
  GITLAB_PROJECTS=config/migration/projects.yml run_itotadori 0 projects --format json
  cp "$tmp/out" "$tmp/legacy-projects"
  "$cli" convert-yaml "$yaml"/*.yml > "$tmp/converted"
  [[ $(wc -l < "$tmp/converted") == 4 ]]
  for converted in "$yaml"/*.json; do
    cmp "$converted" "$json/${converted##*/}"
  done
  GITLAB_PROJECTS=./config/migration/projects.json run_itotadori 0 projects --format json
  cmp "$tmp/out" "$tmp/legacy-projects"
  printf 'projects: { "A (Site)": {path: a/site, code: 001} }\n' > "$yaml/literal.yaml"
  "$cli" convert-yaml "$yaml/literal.yaml" >/dev/null
  jq -e '.projects["A (Site)"].code == "001"' "$yaml/literal.json" >/dev/null
  printf 'existing data\n' > "$yaml/literal.json"
  run_itotadori 2 convert-yaml "$yaml/literal.yaml"
  grep -Fxq 'existing data' "$yaml/literal.json"
  printf 'projects: {}\n' > "$yaml/valid.yml"
  run_itotadori 2 convert-yaml "$yaml/valid.yml" "$yaml/./valid.yml"
  [[ ! -e $yaml/valid.json ]]
  printf 'projects: {}\nprojects: {}\n' > "$yaml/bad.yml"
  run_itotadori 2 convert-yaml "$yaml/valid.yml" "$yaml/bad.yml"
  [[ ! -e $yaml/valid.json && ! -e $yaml/bad.json && ! -s $ITOTADORI_REQUESTS ]]
  ok 'offline YAML migration preserves catalog results and literal codes, checks all inputs and protects existing files'
else
  printf 'skip - YAML migration requires Ruby with Psych or Python 3 with PyYAML\n'
fi

if python3 -c 'import yaml' 2>/dev/null; then
  mkdir "$tmp/python-only" "$tmp/python-catalog"
  cp "$tmp/no-yaml/ruby" "$tmp/python-only/"
  cp config/examples/*.yml "$tmp/python-catalog/"
  PATH="$tmp/python-only:$PATH" "$cli" convert-yaml "$tmp/python-catalog"/*.yml >/dev/null
  for converted in "$tmp/python-catalog"/*.json; do
    cmp "$converted" "$json/${converted##*/}"
  done
  ok 'PyYAML converts all four catalog examples with Ruby unavailable'
fi

# shellcheck source=tests/stage-validation.sh
source tests/stage-validation.sh
