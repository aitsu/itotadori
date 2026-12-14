#!/usr/bin/env bash
set +x
set -euo pipefail
export ITOTADORI_LANG=de

cd "$(dirname "$0")/.."
export ITOTADORI_FIXTURES="$PWD/tests/fixtures"
export PATH="$PWD/tests/mock-bin:$PATH"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/itotadori-tests.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
export ITOTADORI_REQUESTS="$tmp/requests"
export ITOTADORI_SCENARIO=ok
unset ITOTADORI_API_CONCURRENCY ITOTADORI_VIEW ITOTADORI_STAGES
unset GITLAB_TOKEN GITLAB_URL GITLAB_GROUP GITLAB_PROJECTS ITOTADORI_PACKAGES ITOTADORI_PROJECT_INFO
unset ITOTADORI_TEAM_MEMBERS_FILE ITOTADORI_CLIENTS_FILE ITOTADORI_BUILDERS_FILE
unset ITOTADORI_CACHE ITOTADORI_CACHE_DIR ITOTADORI_HTTP_COMPRESSION
unset ITOTADORI_GREP_MAX_FILE_BYTES ITOTADORI_GREP_MAX_TOTAL_BYTES
export ITOTADORI_API_MODE=rest
unset ITOTADORI_BRANCH_FILTER ITOTADORI_BRANCHES ITOTADORI_OPTIONAL_BRANCHES ITOTADORI_VERIFY_PROD ITOTADORI_PROD_JOB ITOTADORI_PROD_ENVIRONMENT
for key in "${!ITOTADORI_STAGE_@}"; do unset "$key"; done
mkdir -p "$tmp/checkout/bin"
cp bin/itotadori "$tmp/checkout/bin/"
cp VERSION "$tmp/checkout/"
cp -R lib "$tmp/checkout/"
cli="$tmp/checkout/bin/itotadori"
config="$tmp/checkout/.env"
: > "$ITOTADORI_REQUESTS"
fixture=tests/fixtures/composer.lock
checks=0

run_itotadori() {
  local expected=$1 actual=0
  shift
  : > "$ITOTADORI_REQUESTS"
  "$cli" "$@" > "$tmp/out" 2> "$tmp/err" || actual=$?
  if [[ $actual != "$expected" ]]; then
    cat "$tmp/err" >&2
    printf 'Expected exit %s, got %s\n' "$expected" "$actual" >&2
    exit 1
  fi
  if [[ -n ${ITOTADORI_EXPECTED_TOKEN:-} ]] && grep -Fq "$ITOTADORI_EXPECTED_TOKEN" "$tmp/err" "$tmp/out" "$ITOTADORI_REQUESTS"; then
    printf 'Token leaked in output or request URL\n' >&2
    exit 1
  fi
}

scan() {
  local expected=$1
  shift
  run_itotadori "$expected" scan "$@"
}

ok() {
  checks=$((checks + 1))
  printf 'ok %d - %s\n' "$checks" "$1"
}

# shellcheck source=tests/language.sh
source tests/language.sh

[[ $("$cli" --version) == "itotadori $(cat VERSION)" ]]
ok 'version works without GitLab configuration'

entrypoints=(bin/*)
[[ ${#entrypoints[@]} == 1 && ${entrypoints[0]} == bin/itotadori && -x bin/itotadori ]]
(
  export PATH="$tmp/checkout/bin:$PATH"
  cd "$tmp"
  itotadori --help > help
  grep -Fxq 'Aitsu Itotadori' help
  itotadori scan --file "$ITOTADORI_FIXTURES/composer.lock" --package drupal/token --format json > path-scan.json 2> path-scan.err
  jq -e 'map(.version) == ["1.15.0"]' path-scan.json >/dev/null
)
ok 'itotadori is the sole CLI and runs via PATH outside the checkout'

scan 0 --file "$fixture" --format json
jq -e --arg src "$fixture" '. == [
  {source:$src, package:"drupal/token", version:"1.15.0", composer_section:"packages"},
  {source:$src, package:"drupal/token_filter", version:"dev-main", composer_section:"packages-dev"}
]' "$tmp/out" >/dev/null
ok 'Composer sections, module type, original versions and source'

scan 0 --file "$fixture" --format json --package drupal/token
jq -e 'map(.package) == ["drupal/token"]' "$tmp/out" >/dev/null
ok 'exact name excludes drupal/token_filter'

scan 0 --file "$fixture" --format json --package example/helper
jq -e 'map(.version) == ["v1.0.0"]' "$tmp/out" >/dev/null
ok 'explicit name includes other Composer types'

scan 0 --file "$fixture" --package drupal/missing --format json
[[ $(cat "$tmp/out") == '[]' ]]
grep -Fq 'Keine Treffer für drupal/missing. Ausgewertete Lockdateien: 1.' "$tmp/err"
ok 'successful empty JSON result'

scan 0 --file "$fixture" --package drupal/token
grep -Eq '^Quelle +Paket +Lock-Version$' "$tmp/out"
grep -Eq '^tests/fixtures/composer.lock +drupal/token +1\.15\.0$' "$tmp/out"
ok 'default table output'

if command -v script >/dev/null; then
  # BSD and util-linux script both start $SHELL on a pseudo-terminal.
  cat > "$tmp/tty-scan" <<'SCRIPT'
#!/bin/sh
exec ./bin/itotadori scan --file "$ITOTADORI_FIXTURES/composer.lock" --package drupal/token --format json > result.json
SCRIPT
  chmod 700 "$tmp/tty-scan"
  (cd "$tmp/checkout" && SHELL="$tmp/tty-scan" script -q /dev/null </dev/null) | tr -d '\r' > "$tmp/terminal"
  jq -es 'length == 1 and (.[0] | map(.version)) == ["1.15.0"]' "$tmp/checkout/result.json" >/dev/null
  awk '/^API-Statistik$/ && prev == "" { heading=1 }
       heading && /^  Anfragen +Gesamt 0 \| GraphQL 0 \| REST 0$/ { requests=1 }
       heading && /^  Fehler +HTTP 0 \| Netzwerk 0 \| GraphQL 0$/ { errors=1 }
       heading && /^  REST-Fallbacks +0 \| Lockdateien 1$/ { locks=1 }
       { prev=$0 } END { exit !(requests && errors && locks) }' "$tmp/terminal"
  ok 'terminal stderr separates API counters while stdout stays valid JSON'
fi

scan 0 --file "$fixture" --package ' drupal/token_filter, example/helper ' \
  --package drupal/token --package drupal/token_filter --format json
jq -e 'map(.package) == ["drupal/token","drupal/token_filter","example/helper"]
  and map(.composer_section) == ["packages","packages-dev","packages"]' "$tmp/out" >/dev/null
ok 'combined repeated and comma-separated exact filters are sorted and deduplicated'

scan 0 --file "$fixture" --package drupal/token,drupal/admin_toolbar
grep -Eq 'drupal/admin_toolbar +n/a$' "$tmp/out"
grep -Eq 'drupal/token +1\.15\.0$' "$tmp/out"
scan 0 --file "$fixture" --package drupal/token,drupal/admin_toolbar --only-present
[[ $(wc -l < "$tmp/out") -eq 2 ]]
grep -Fq 'Geprüfte Kombinationen 2 | Treffer 1 | Ausgegebene Zeilen 1' "$tmp/err"
scan 0 --file "$fixture" --package drupal/admin_toolbar --format json --include-missing
jq -e --arg src "$fixture" '. == [{source:$src,package:"drupal/admin_toolbar",status:"missing_package"}]' "$tmp/out" >/dev/null
ok 'local missing packages have no invented version or Composer section'

printf 'ITOTADORI_PACKAGES="\r\n  drupal/token_filter\r\n\r\n example/helper,drupal/token_filter\r\n"\r\n' > "$config"
scan 0 --file "$fixture" --env-package-list --package drupal/token_filter --format json
jq -e 'map(.package) == ["drupal/token_filter","example/helper"]' "$tmp/out" >/dev/null
scan 0 --file "$fixture" --format json
jq -e 'map(.package) == ["drupal/token","drupal/token_filter"]' "$tmp/out" >/dev/null
ITOTADORI_PACKAGES=example/helper scan 0 --file "$fixture" --env-package-list --format json
jq -e 'map(.package) == ["example/helper"]' "$tmp/out" >/dev/null
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'offline package list is explicit, supports CRLF and respects environment precedence'

printf 'ITOTADORI_PACKAGES="\ndrupal/token\nGITLAB_GROUP=team\n' > "$config"
scan 2 --file "$fixture" --env-package-list
grep -Fq 'Offenes Anführungszeichen' "$tmp/err"
: > "$config"
scan 2 --file "$fixture" --env-package-list
grep -Fq 'ITOTADORI_PACKAGES' "$tmp/err"
scan 2 --file "$fixture" --include-missing --only-present
for invalid in ' ' 'drupal/token,' ',drupal/token' 'drupal/token,,drupal/admin_toolbar' 'drupal/*'; do
  scan 2 --file "$fixture" --package "$invalid"
done
for option in --only-present --include-missing --env-package-list; do
  run_itotadori 2 doctor "$option"
done
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'invalid filters, empty lists and conflicting or scan-only flags fail before requests'

scan 1 --file tests/fixtures/invalid.lock --package drupal/token --format json --include-missing
[[ $(cat "$tmp/out") == '[]' ]]
ok 'an unreadable lock never produces a missing-package row'

scan 1 --file tests/fixtures/invalid.lock --format json
grep -q 'Ungültiges JSON' "$tmp/err"
[[ $(cat "$tmp/out") == '[]' ]]
ok 'invalid JSON reports failure'

printf '%s\n' '{"packages":[{"name":"a/b","version":"1","type":"drupal-module"},{}]}' > "$tmp/bad.lock"
scan 1 --file "$tmp/bad.lock" --format json
[[ $(cat "$tmp/out") == '[]' ]]
ok 'malformed package cannot leave partial rows'

scan 1 --file "$tmp/missing.lock" --format json
grep -q 'Lockdatei fehlt' "$tmp/err"
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'missing local file, local scans without network or token'

group_args=(--gitlab-url https://gitlab.example.org/gitlab/ --group bereich/team --format json)
scan 2 "${group_args[@]}"
grep -q 'GITLAB_TOKEN fehlt' "$tmp/err"
grep -Fq "$(cd -P "$tmp/checkout" && pwd -P)/.env" "$tmp/err"
ok 'remote mode requires a token'

# The mock checks the header using an ephemeral value generated for this run.
export GITLAB_TOKEN="fixture-$RANDOM-$RANDOM"
export ITOTADORI_EXPECTED_TOKEN="$GITLAB_TOKEN"
scan 0 "${group_args[@]}" --package drupal/missing
[[ $(cat "$tmp/out") == '[]' ]]
grep -q 'ohne-lock (main): composer.lock fehlt' "$tmp/err"
grep -Fq 'Keine Treffer für drupal/missing. Ausgewertete Lockdateien: 10.' "$tmp/err"
ok 'accessible repository without a lock is a normal skip'

ITOTADORI_SCENARIO=denied scan 1 "${group_args[@]}" --package drupal/admin_toolbar --include-missing
jq -e 'length == 4 and map(.stages.MAIN.status) == ["unknown","missing_lock","missing_package","missing_package"]' "$tmp/out" >/dev/null
grep -Fq 'Projekte | Gesamt 4 | Vollständig 3 | Unvollständig 1' "$tmp/err"
grep -Fq 'Paket drupal/admin_toolbar | Vorhanden 0 | n/a 2 | Unbekannt 2' "$tmp/err"
ok 'full group output distinguishes inaccessible repositories, missing locks and absent packages'

[[ $(cat "$tmp/err") == *$'\n\nZusammenfassung\nProjekte | '*$'\n\nDatenabruf und Laufzeit\nKompression | '*$'\n\nAPI-Statistik | Gesamt '* ]]
ok 'redirected stats separate result, transfer and API groups on a partial scan'

ITOTADORI_SCENARIO=empty-group
scan 0 "${group_args[@]}" --package drupal/token
[[ $(cat "$tmp/out") == '[]' ]]
[[ $(head -n 1 "$tmp/err") == 'Lade Projekte der Gruppe bereich/team (Seite 1)'* ]]
grep -q 'keine sichtbaren Projekte' "$tmp/err"
grep -q 'Ausgewertete Lockdateien: 0' "$tmp/err"
ok 'empty group shows lookup progress and explains the empty JSON result'

for ITOTADORI_SCENARIO in denied hidden masked-file network invalid; do
  scan 1 "${group_args[@]}" --package drupal/token
  jq -e 'map([.source, .package, .stages.MAIN.version, .stages.MAIN.composer_section]) == [
    ["bereich/team/sub/tiefer/alpha", "drupal/token", "1.15.0", "packages"],
    ["bereich/team/zeta", "drupal/token", "1.16.0-beta1", "packages-dev"]
  ]' "$tmp/out" >/dev/null
  case $ITOTADORI_SCENARIO in
    denied) diagnostic='Zugriff verweigert (HTTP 403)' ;;
    hidden) diagnostic='kein Zugriff (HTTP 404)' ;;
    masked-file) diagnostic='composer.lock ist vorhanden, aber nicht abrufbar' ;;
    network) diagnostic='Netzwerk- oder Übertragungsfehler (curl 28)' ;;
    invalid) diagnostic='Ungültiges JSON' ;;
  esac
  grep -Fq "$diagnostic" < <(grep -F 'bereich/team/gesperrt' "$tmp/err")
  grep -q 'Scan unvollständig' "$tmp/err"
  if grep -Fq 'Keine Treffer' "$tmp/err"; then exit 1; fi
  if grep -Fq "$GITLAB_TOKEN" "$tmp/out" "$tmp/err" "$ITOTADORI_REQUESTS"; then exit 1; fi
  ok "subgroups and pagination continue after $ITOTADORI_SCENARIO, sorted partial result"
done

ITOTADORI_SCENARIO=broken-page
scan 1 "${group_args[@]}"
jq -e 'length == 2 and all(.[]; .stages.MAIN.composer_section == "packages-dev")' "$tmp/out" >/dev/null
grep -q 'Seite 2: Ungültiges JSON' "$tmp/err"
ok 'invalid project list preserves earlier pages'

ITOTADORI_SCENARIO=ok
unset GITLAB_TOKEN
{
  printf 'GITLAB_TOKEN="%s"\r\n' "$ITOTADORI_EXPECTED_TOKEN"
  printf "GITLAB_URL = 'https://gitlab.example.org/gitlab/'\r\n"
  printf 'GITLAB_GROUP=bereich/team\r\n'
} > "$config"
scan 0 --package drupal/token --format json
jq -e 'length == 3' "$tmp/out" >/dev/null
ok 'group, URL and token from the checkout .env, including CRLF and quotes'

printf '%s\n' 'GITLAB_PROJECTS=zeta, https://gitlab.example.org/gitlab/bereich/team/sub/tiefer/alpha.git, bereich/team/zeta' >> "$config"
: > "$ITOTADORI_REQUESTS"
scan 0 --package drupal/token --format json
jq -e 'map(.source) == ["bereich/team/sub/tiefer/alpha","bereich/team/zeta"]
  and .[0].stages.CI == {branch:"ci",status:"ok",version:"1.16.0-beta1",composer_section:"packages-dev"}
  and .[0].stages.TEST == {branch:"test",status:"missing_package"}
  and .[1].stages.CI == (.[1].stages.MAIN + {same_as:"MAIN"})' "$tmp/out" >/dev/null
[[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 12 ]]
grep -Fxq 'Scanplan | Projekte 2 | Branches 8 | Stages 0 | Anfragelimit 1' "$tmp/err"
grep -Fxq 'Starte Projekt 1/2' "$tmp/err"
[[ $(grep -m1 '^Lade Projektdaten' "$tmp/err") == 'Lade Projektdaten für bereich/team/sub/tiefer/alpha'* ]]
ok 'select by short name, full path or HTTPS URL, resolving duplicates once'

scan 0 --package drupal/token
grep -Eq '^Projekt +Paket +MAIN Branch +CI Stage +TEST Stage +REF Stage$' "$tmp/out"
grep -Eq 'zeta +drupal/token +1\.16\.0-beta1 +wie MAIN ' "$tmp/out"
grep -Eq 'alpha +drupal/token +1\.15\.0 +1\.16\.0-beta1 +n/a +1\.15\.0$' "$tmp/out"
ok 'branch matrix, optional CI fallback and missing package marker'

scan 0 --format json
jq -e 'map(.package) == ["drupal/redirect","drupal/token","drupal/token_filter","drupal/token"]
  and .[0].stages.MAIN.status == "missing_package" and .[0].stages.TEST.version == "1.10.0"' "$tmp/out" >/dev/null
ok 'unfiltered matrix includes packages unique to a later branch'

ITOTADORI_API_MODE=graphql ITOTADORI_SCENARIO=large-transfer GITLAB_PROJECTS=bereich/team/zeta scan 0 --package drupal/token --format json
grep -Fq 'Download 10 MB | Upload 90 MB | Gesamt 100 MB | Pro Projekt 100 MB' "$tmp/err"
jq -e 'length == 1 and .[0].package == "drupal/token"' "$tmp/out" >/dev/null
ok 'large HTTP transfers use decimal MB on stderr and preserve scan JSON'

printf 'ITOTADORI_PACKAGES="\ndrupal/token\ndrupal/admin_toolbar\n"\n' >> "$config"
for mode in graphql rest; do
  ITOTADORI_API_MODE=$mode scan 0 --env-package-list --package 'drupal/token,drupal/redirect' --format json --include-missing
  jq -e 'length == 6 and map(.package) == (["drupal/admin_toolbar","drupal/redirect","drupal/token"] | . + .)
    and .[1].stages.TEST.version == "1.10.0" and .[4].stages.CI.status == "missing_package"
    and .[5].stages.CI.same_as == "MAIN" and all(.[]; has("result") | not)' "$tmp/out" >/dev/null
  grep -Fq 'Paket drupal/token | Vorhanden 2 | n/a 0 | Unbekannt 0' "$tmp/err"
  grep -Fq 'Paket drupal/redirect | Vorhanden 1 | n/a 1 | Unbekannt 0' "$tmp/err"
  grep -Fq 'Paket drupal/admin_toolbar | Vorhanden 0 | n/a 2 | Unbekannt 0' "$tmp/err"
  if [[ $mode == graphql ]]; then
    cp "$tmp/out" "$tmp/full"
    [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 2 ]]
    grep -Fq 'Download 1 kB | Upload 200 B | Gesamt 1.2 kB | Pro Projekt 600 B' "$tmp/err"
    grep -Fq 'API 0.500 s | Pro Anfrage 0.250 s | Maximum 0.250 s | Anfragen pro Projekt 1.00 | Max. parallel 1' "$tmp/err"
  else
    cmp "$tmp/full" "$tmp/out"
    [[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 12 ]]
    grep -Fq 'Download 2.4 kB | Upload 0 B | Gesamt 2.4 kB | Pro Projekt 1.2 kB' "$tmp/err"
    grep -Fq 'API 1.500 s | Pro Anfrage 0.125 s | Maximum 0.125 s | Anfragen pro Projekt 6.00' "$tmp/err"
  fi
  ok "$mode uses one scan for three packages and measures bytes and timings per request"

  ITOTADORI_API_MODE=$mode scan 0 --package drupal/redirect,drupal/admin_toolbar
  [[ $(wc -l < "$tmp/out") -eq 5 ]]
  grep -Eq 'zeta +drupal/redirect +n/a +n/a +n/a +n/a$' "$tmp/out"
  ITOTADORI_API_MODE=$mode scan 0 --package drupal/redirect,drupal/admin_toolbar --only-present
  [[ $(wc -l < "$tmp/out") -eq 2 ]]
  grep -Fq 'Geprüfte Kombinationen 4 | Treffer 1 | Ausgegebene Zeilen 1' "$tmp/err"
  grep -Fq 'Paket drupal/redirect | Vorhanden 1 | n/a 1 | Unbekannt 0' "$tmp/err"
  ok "$mode shows absent packages by default and retains coverage statistics with --only-present"

  ITOTADORI_API_MODE=$mode scan 0
  [[ $(wc -l < "$tmp/out") -eq 7 ]]
  grep -Eq 'zeta +drupal/token_filter +n/a +n/a +n/a +n/a$' "$tmp/out"
  ITOTADORI_API_MODE=$mode scan 0 --only-present
  [[ $(wc -l < "$tmp/out") -eq 5 ]]
  ok "$mode compares the union of all modules without implicitly selecting ITOTADORI_PACKAGES"

  ITOTADORI_API_MODE=$mode GITLAB_PROJECTS=bereich/team/zeta,bereich/team/gesperrt scan 1 --package drupal/admin_toolbar
  grep -Eq 'gesperrt +drupal/admin_toolbar +unbekannt +unbekannt +unbekannt +unbekannt$' "$tmp/out"
  grep -Fq 'Projekte | Gesamt 2 | Vollständig 1 | Unvollständig 1' "$tmp/err"
  grep -Fq 'Paket drupal/admin_toolbar | Vorhanden 0 | n/a 1 | Unbekannt 1' "$tmp/err"
  ok "$mode retains failed project lookups without asserting absence"
done
ITOTADORI_PACKAGES='drupal/token,,drupal/admin_toolbar' scan 2 --env-package-list
[[ ! -s $ITOTADORI_REQUESTS ]]
ITOTADORI_PACKAGES='' scan 2 --env-package-list --package drupal/token
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'an invalid configured package list stops a GitLab scan before the first request'

export GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha
for ITOTADORI_SCENARIO in ci-denied ci-invalid partial-inventory; do
  scan 1 --format json --package drupal/token
  jq -e '.[0].stages.CI == {status:"unknown",branch:"ci"}
    and .[0].stages.REF.version == "1.15.0"' "$tmp/out" >/dev/null
  ok "no CI fallback on $ITOTADORI_SCENARIO"
done
ITOTADORI_SCENARIO=ci-no-lock
scan 0 --format json --package drupal/token
jq -e '.[0].stages.CI == {status:"missing_lock",branch:"ci"}' "$tmp/out" >/dev/null
ok 'a missing lock on an existing CI branch does not select MAIN'

ITOTADORI_SCENARIO=missing-ref
scan 1 --format json --package drupal/token
jq -e '.[0].stages.REF.status == "missing_branch"' "$tmp/out" >/dev/null
grep -q 'Branch ref fehlt' "$tmp/err"
ok 'missing required branch returns partial results'

ITOTADORI_SCENARIO=ok
export GITLAB_PROJECTS='bereich/team/gesperrt,bereich/team/zeta'
scan 1 --package drupal/token --format json
jq -e 'map(.source) == ["bereich/team/zeta"]' "$tmp/out" >/dev/null
grep -q 'gesperrt: Zugriff verweigert' "$tmp/err"
ok 'project selection from environment overrides file and survives lookup failure'

scan 0 "${group_args[@]}" --package drupal/token
jq -e 'length == 3' "$tmp/out" >/dev/null
ok 'explicit group overrides project selection'

: > "$ITOTADORI_REQUESTS"
export GITLAB_PROJECTS='https://other.example.org/bereich/portal'
scan 2 --format json
[[ ! -s $ITOTADORI_REQUESTS ]]
scan 2 --gitlab-url https://other.example.org --group bereich/team
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'foreign project URL and mismatched token destination rejected before requests'

unset GITLAB_PROJECTS
export GITLAB_TOKEN="override-$RANDOM-$RANDOM"
export ITOTADORI_EXPECTED_TOKEN="$GITLAB_TOKEN"
scan 0 --package drupal/token --format json
jq -e 'length == 2' "$tmp/out" >/dev/null
ok 'environment token takes precedence'

printf 'touch "%s"\n' "$tmp/config-executed" >> "$config"
scan 2 --format json
grep -q 'Ungültiger Eintrag in .env' "$tmp/err"
[[ ! -e $tmp/config-executed ]]
if grep -Fq "$ITOTADORI_EXPECTED_TOKEN" "$tmp/err" "$tmp/out" "$ITOTADORI_REQUESTS"; then exit 1; fi
scan 0 --file "$fixture" --format json
jq -e 'length == 2' "$tmp/out" >/dev/null
ok 'configuration is data, local mode ignores even a malformed .env'

unset GITLAB_TOKEN
{
  printf 'GITLAB_PROJECTS="\r\n'
  for ((i=1; i<=24; i++)); do printf '  site-%02d\r\n' "$i"; done
  printf '\r\n"\r\nGITLAB_GROUP=bereich/team\r\n'
  printf 'GITLAB_URL=https://gitlab.example.org/gitlab\r\nGITLAB_TOKEN=%s' "$ITOTADORI_EXPECTED_TOKEN"
} > "$config"
: > "$ITOTADORI_REQUESTS"
scan 0 --package drupal/token --format json
jq -e 'length == 24 and (map(.source) | unique | length) == 24
  and .[0].source == "bereich/team/site-01" and .[-1].source == "bereich/team/site-24"
  and all(.[]; .stages.MAIN.version == "1.15.0" and .stages.CI.same_as == "MAIN")' "$tmp/out" >/dev/null
[[ $(wc -l < "$ITOTADORI_REQUESTS") -eq 120 ]]
ok '24 distinct projects from a quoted multiline .env value with CRLF'

printf "\nGITLAB_PROJECTS='\n  \n'\n" >> "$config"
scan 0 --package drupal/token --format json
jq -e 'length == 3' "$tmp/out" >/dev/null
ok 'blank multiline selection uses the configured group'

printf 'GITLAB_PROJECTS="\nsite-01\n' >> "$config"
: > "$ITOTADORI_REQUESTS"
scan 2 --format json
grep -q 'Offenes Anführungszeichen' "$tmp/err"
[[ ! -s $ITOTADORI_REQUESTS ]]
printf 'GITLAB_TOKEN=%s\n' "$ITOTADORI_EXPECTED_TOKEN" >> "$config"
scan 2 --format json
grep -q 'Offenes Anführungszeichen' "$tmp/err"
if grep -Fq "$ITOTADORI_EXPECTED_TOKEN" "$tmp/err"; then exit 1; fi
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'unclosed multiline selection fails before lookup or subsequent assignments'

cp tests/fixtures/legacy.env "$config"
export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_PROJECTS=bereich/team/zeta
ITOTADORI_SCENARIO=release-profile scan 0 --format json --package drupal/token
jq -e '.[0].stages | keys_unsorted == ["MAIN","DEVELOPMENT","STAGING","RELEASE"]' "$tmp/out" >/dev/null
if grep -Eq 'jobs|deployments|pipelines' "$ITOTADORI_REQUESTS"; then exit 1; fi
ok 'the legacy configuration does not request deployment evidence until enabled'

(
  export ITOTADORI_SCENARIO=release-profile ITOTADORI_VERIFY_PROD=true
  export GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha,bereich/team/zeta
  for ITOTADORI_API_MODE in rest graphql; do
    scan 0 --package drupal/core --format json
    jq -e 'length == 2 and all(.[]; (.stages | keys_unsorted) == ["MAIN","DEVELOPMENT","STAGING","RELEASE","PROD"])
      and .[0].stages.DEVELOPMENT.branch == "develop" and .[0].stages.DEVELOPMENT.version == "11.2.1"
      and .[1].stages.DEVELOPMENT.same_as == "MAIN"
      and .[0].stages.RELEASE.version == "10.4.6" and all(.[]; .stages.PROD.same_as == "RELEASE")' "$tmp/out" >/dev/null
  done
)
ok 'both APIs distinguish development fallback, release locks and production evidence'

cat > "$config" <<'CONFIG'
ITOTADORI_BRANCHES=main,release/next,ref,ci
ITOTADORI_OPTIONAL_BRANCHES=ci
ITOTADORI_STAGE_TEST=release/next
ITOTADORI_STAGE_ABNAHME=ref
ITOTADORI_STAGE_CI=ci,main
CONFIG
scan 0 --format json --package drupal/token
jq -e '.[0].stages | keys_unsorted == ["MAIN","TEST","ABNAHME","CI"]
  and .TEST.branch == "release/next" and .CI.same_as == "MAIN"' "$tmp/out" >/dev/null
scan 0 --package drupal/token
grep -Eq '^Projekt +Paket +MAIN Branch +TEST Stage +ABNAHME Stage +CI Stage$' "$tmp/out"
ok 'custom branch order, stage names and a branch containing a slash'

export ITOTADORI_STAGE_CI=ci
scan 0 --format json --package drupal/token
jq -e '.[0].stages.CI.status == "missing_branch"' "$tmp/out" >/dev/null
ok 'environment mapping overrides the file and can disable fallback'

: > "$ITOTADORI_REQUESTS"
export ITOTADORI_STAGE_CI=ci,typo
scan 2 --format json
[[ ! -s $ITOTADORI_REQUESTS ]]
unset ITOTADORI_STAGE_CI
export ITOTADORI_VERIFY_PROD=invalid
scan 2 --format json
grep -Fq ITOTADORI_VERIFY_PROD "$tmp/err"
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'invalid mapping and invalid verification flag are explicit configuration errors'

unset ITOTADORI_VERIFY_PROD ITOTADORI_API_MODE
# Exercise the built-in defaults independently of the shipped example profile.
: > "$config"
GITLAB_PROJECTS=$(for ((i=1; i<=25; i++)); do printf 'bereich/team/site-%02d\n' "$i"; done)
token_scan=(--format json --package drupal/token)
scan 0 "${token_scan[@]}"
jq -e 'length == 25 and all(.[]; .stages.CI.same_as == "MAIN" and .stages.REF.version == "1.15.0")' "$tmp/out" >/dev/null
grep -Fq 'Gesamt 25 | GraphQL 25 | REST 0' "$tmp/err"
grep -Fq 'REST-Fallbacks 0 | Lockdateien 75' "$tmp/err"
cp "$tmp/out" "$tmp/graphql"
export ITOTADORI_API_MODE=rest
scan 0 "${token_scan[@]}"
cmp "$tmp/graphql" "$tmp/out"
grep -Fq 'Gesamt 125 | GraphQL 0 | REST 125' "$tmp/err"
ok '25 sites with three branches yield identical results in 25 GraphQL or 125 REST requests'

alpha=bereich/team/sub/tiefer/alpha
GITLAB_PROJECTS="$alpha,bereich/team/zeta"
scan 0 --format json
cp "$tmp/out" "$tmp/rest"
ITOTADORI_API_MODE=graphql
scan 0 "${group_args[@]}"
cmp "$tmp/rest" "$tmp/out"
grep -Fq 'Gesamt 4 | GraphQL 4 | REST 0' "$tmp/err"
ok 'two GraphQL group pages include subgroups, exclude shared projects and match REST'

for ITOTADORI_API_MODE in graphql rest; do
  GITLAB_PROJECTS="$alpha,bereich/team/zeta"
  ITOTADORI_SCENARIO=mixed-main
  scan 0 "${token_scan[@]}"
  jq -e 'length == 2 and .[0].stages.MAIN.branch == "main"
    and (.[1].stages | keys_unsorted == ["MAIN","CI","TEST","REF"]
      and .MAIN == {branch:"master",status:"ok",version:"1.15.0",composer_section:"packages"}
      and .CI == (.MAIN + {same_as:"MAIN"}))' "$tmp/out" >/dev/null
  grep -Fq 'Lockdateien 7' "$tmp/err"
  if [[ $ITOTADORI_API_MODE == graphql ]]; then
    grep -Fq 'Gesamt 2 | GraphQL 2 | REST 0' "$tmp/err"
    cp "$tmp/out" "$tmp/mixed-main"
  else
    grep -Fq 'Gesamt 12 | GraphQL 0 | REST 12' "$tmp/err"
    cmp "$tmp/mixed-main" "$tmp/out"
  fi
  ok "$ITOTADORI_API_MODE resolves main and master per project without extra requests"

  ITOTADORI_SCENARIO=master-only
  scan 0 --package drupal/token
  grep -Eq '^Projekt +Paket +MAIN Branch +CI Stage +TEST Stage +REF Stage$' "$tmp/out"
  grep -Eq 'zeta +drupal/token +1\.15\.0 +wie MAIN ' "$tmp/out"
  grep -Eq 'alpha +drupal/token +1\.15\.0 +1\.16\.0-beta1 ' "$tmp/out"
  ok "$ITOTADORI_API_MODE keeps an independent CI branch alongside master"

  GITLAB_PROJECTS=bereich/team/zeta
  ITOTADORI_SCENARIO=both-main
  scan 0 "${token_scan[@]}"
  jq -e '.[0].stages.MAIN | .branch == "main" and .version == "1.16.0-beta1"' "$tmp/out" >/dev/null
  grep -Fq 'Lockdateien 3' "$tmp/err"
  ok "$ITOTADORI_API_MODE prefers main and ignores unused master data"

  ITOTADORI_SCENARIO=main-denied
  scan 1 "${token_scan[@]}"
  jq -e '.[0].stages.MAIN == {branch:"main",status:"unknown"}' "$tmp/out" >/dev/null
  ITOTADORI_SCENARIO=main-no-lock
  scan 0 "${token_scan[@]}"
  jq -e '.[0].stages.MAIN == {branch:"main",status:"missing_lock"}' "$tmp/out" >/dev/null
  ok "$ITOTADORI_API_MODE never substitutes master for errors or missing files on main"

  ITOTADORI_SCENARIO=no-base
  scan 1 "${token_scan[@]}"
  jq -e '.[0].stages.MAIN == {branch:"main",status:"missing_branch"}' "$tmp/out" >/dev/null
  grep -q 'Branch main fehlt' "$tmp/err"
  ok "$ITOTADORI_API_MODE still requires a base branch"

  ITOTADORI_SCENARIO=master-only
  ITOTADORI_BRANCHES=main,ci,test,ref,master scan 1 "${token_scan[@]}"
  jq -e '.[0].stages | .MAIN.status == "missing_branch" and .MASTER.version == "1.15.0"' "$tmp/out" >/dev/null
  ok "$ITOTADORI_API_MODE preserves an explicit separate master column"
done

GITLAB_PROJECTS=$alpha
ITOTADORI_SCENARIO=partial-master
scan 1 "${token_scan[@]}"
jq -e '.[0].stages.MAIN == {branch:"main",status:"unknown"}' "$tmp/out" >/dev/null
ok 'an incomplete REST inventory cannot establish the absence of main'

GITLAB_PROJECTS="$alpha,bereich/team/zeta"
ITOTADORI_API_MODE=auto
for ITOTADORI_SCENARIO in no-schema offline-graphql malformed-graphql; do
  scan 0 --format json
  cmp "$tmp/rest" "$tmp/out"
  grep -Fq 'Gesamt 13 | GraphQL 1 | REST 12' "$tmp/err"
  grep -Fq 'REST-Fallbacks 1 | Lockdateien 7' "$tmp/err"
  grep -Fq 'Download 2.9 kB | Upload 100 B | Gesamt 3 kB' "$tmp/err"
  grep -Fq 'API 1.750 s | Pro Anfrage 0.135 s | Maximum 0.250 s' "$tmp/err"
  grep -Fq 'Projekte | Gesamt 2 | Vollständig 2 | Unvollständig 0' "$tmp/err"
  ok "one fallback for the entire scan after $ITOTADORI_SCENARIO"
done
ITOTADORI_SCENARIO=no-schema
scan 0 "${group_args[@]}" --package drupal/token
jq -e 'length == 3' "$tmp/out" >/dev/null
grep -Fq 'REST-Fallbacks 1' "$tmp/err"
ok 'unsupported GraphQL group query falls back to REST group pagination'

ITOTADORI_API_MODE=graphql
GITLAB_PROJECTS=$alpha
scan 1 "${token_scan[@]}"
[[ $(cat "$tmp/out") == '[]' ]]
grep -Fq 'GraphQL-Fehler 1 | REST-Fallbacks 0' "$tmp/err"
ok 'forced GraphQL reports incompatible schemas without REST requests'

ITOTADORI_API_MODE=auto
for ITOTADORI_SCENARIO in auth graphql-network; do
  scan 1 "${token_scan[@]}"
  grep -Fq 'Gesamt 1 | GraphQL 1 | REST 0' "$tmp/err"
  if [[ $ITOTADORI_SCENARIO == auth ]]; then grep -Fq 'HTTP-Fehler 1' "$tmp/err"
  else
    grep -Fq 'Netzwerkfehler 1' "$tmp/err"
    grep -Fq 'Download 12 B | Upload 20 B | Gesamt 32 B' "$tmp/err"
  fi
  ok "no fallback on $ITOTADORI_SCENARIO"
done
for ITOTADORI_SCENARIO in invalid-lock partial-graphql; do
  scan 1 "${token_scan[@]}"
  jq -e '.[0].stages | .CI.status == "unknown" and .REF.version == "1.15.0"' "$tmp/out" >/dev/null
  grep -Fq 'REST-Fallbacks 0 | Lockdateien 3' "$tmp/err"
  ok "preserve readable branches on $ITOTADORI_SCENARIO"
done
ITOTADORI_SCENARIO=missing-lock
scan 0 "${token_scan[@]}"
jq -e '.[0].stages.CI.status == "missing_lock"' "$tmp/out" >/dev/null
ok 'a confirmed CI branch without a lock never inherits MAIN via GraphQL'
ITOTADORI_SCENARIO=more-branches
scan 0 "${token_scan[@]}"
jq -e '.[0].stages.CI.version == "1.16.0-beta1"' "$tmp/out" >/dev/null
grep -Fq 'Gesamt 2 | GraphQL 2 | REST 0' "$tmp/err"
ok 'GraphQL branch pagination finds CI after the first page'

ITOTADORI_SCENARIO=truncated
GITLAB_PROJECTS="$alpha,bereich/team/zeta"
scan 0 "${token_scan[@]}"
jq -e 'length == 2 and .[0].stages.MAIN.version == "1.15.0"' "$tmp/out" >/dev/null
grep -Fq 'GraphQL 2 | REST 7' "$tmp/err"
grep -Fq 'REST-Fallbacks 1 | Lockdateien 7' "$tmp/err"
ok 'a truncated GraphQL blob retries the project exactly once using REST'

ITOTADORI_SCENARIO=ok
GITLAB_PROJECTS=bereich/team/gesperrt,bereich/team/zeta
scan 1 "${token_scan[@]}"
jq -e 'map(.source) == ["bereich/team/zeta"]' "$tmp/out" >/dev/null
grep -Fq 'GraphQL 2 | REST 0' "$tmp/err"
ok 'a hidden GraphQL project does not stop the next lookup'

GITLAB_PROJECTS="$alpha,bereich/team/zeta"
run_itotadori 0 doctor
grep -Eq 'Gebündelte Abfrage +OK' "$tmp/out"
grep -Eq 'Empfohlener API-Modus +graphql' "$tmp/out"
grep -Fq 'Gesamt 3 | GraphQL 2 | REST 1' "$tmp/err"
ok 'doctor checks both APIs and bundles exactly one project'
ITOTADORI_SCENARIO=no-schema
run_itotadori 0 doctor
grep -Eq 'Empfohlener API-Modus +rest' "$tmp/out"
grep -Fq 'REST-Fallbacks 1' "$tmp/err"
ok 'doctor tests the actual project schema before recommending GraphQL'
ITOTADORI_SCENARIO=auth
run_itotadori 1 doctor
grep -Fq 'HTTP-Fehler 2' "$tmp/err"
ok 'doctor returns a failure with final statistics for an invalid token'

ITOTADORI_SCENARIO=partial-graphql
run_itotadori 1 doctor
grep -Eq 'Lockdatei-Abfrage +unvollständig' "$tmp/out"
grep -Eq 'Gebündelte Abfrage +nicht erfolgreich' "$tmp/out"
ok 'doctor does not report full success for a partial GraphQL result'

unset ITOTADORI_API_MODE
ITOTADORI_SCENARIO=ok
printf 'ITOTADORI_API_MODE=rest\n' > "$config"
run_itotadori 0 doctor
grep -Fq 'GraphQL 0 | REST 8' "$tmp/err"
grep -Eq 'Empfohlener API-Modus +rest' "$tmp/out"
ok 'doctor honors an API mode set only in .env'

: > "$config"
GITLAB_PROJECTS=''
run_itotadori 0 doctor
grep -Fq 'Gesamt 2 | GraphQL 1 | REST 1' "$tmp/err"
grep -Fq 'Für den Projekttest' "$tmp/out"
ok 'doctor can check authentication without a project or group'

for target in 'a/b,c/d' 'https://other.example/owner/name' 'a/../b' $'team/a\nteam/b' ' '; do
  run_itotadori 2 doctor --project "$target"
  [[ ! -s $ITOTADORI_REQUESTS ]]
done
run_itotadori 2 doctor --project a/b --project a/c
run_itotadori 2 doctor --project
scan 2 --project a/b
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'doctor accepts exactly one valid project on the configured GitLab instance'

GITLAB_PROJECTS=bereich/team/gesperrt
run_itotadori 0 doctor --group bereich/team --project zeta
grep -Eq '^Projekt +bereich/team/zeta$' "$tmp/out"
grep -Eq '^PROD +deaktiviert' "$tmp/out"
if grep -Eq 'gesperrt|/groups/|/jobs\?|deployments' "$ITOTADORI_REQUESTS" "$tmp/err"; then exit 1; fi
ok 'targeted doctor resolves a short name and does not scan the configured selection or group'

GITLAB_PROJECTS=bereich/team/zeta
cat > "$config" <<'CONFIG'
ITOTADORI_VERIFY_PROD=true
ITOTADORI_PROD_JOB=build-deploy-prod
ITOTADORI_PROD_ENVIRONMENT=
CONFIG
export ITOTADORI_API_MODE
for ITOTADORI_API_MODE in graphql rest; do
  ITOTADORI_SCENARIO=ok
  scan 0 "${token_scan[@]}"
  jq -e '.[0].stages | keys_unsorted == ["MAIN","CI","TEST","REF","PROD"]
    and .PROD == {status:"ok",same_as:"REF"}' "$tmp/out" >/dev/null
  if [[ $ITOTADORI_API_MODE == graphql ]]; then
    grep -Fq 'Gesamt 1 | GraphQL 1 | REST 0' "$tmp/err"
  else
    grep -Fq 'Gesamt 7 | GraphQL 0 | REST 7' "$tmp/err"
  fi
  ok "$ITOTADORI_API_MODE confirms the job on the current REF commit without a PROD version"

  ITOTADORI_STAGE_ABNAHME=ref scan 0 --package drupal/token
  grep -Eq 'ABNAHME Stage +PROD Stage$' "$tmp/out"
  grep -Eq 'wie ABNAHME$' "$tmp/out"
  ok "$ITOTADORI_API_MODE uses the last configured stage label for PROD"

  for ITOTADORI_SCENARIO in prod-none prod-manual prod-running prod-failed prod-stale prod-other-ref prod-wrong-job prod-tag prod-pending prod-canceled prod-skipped; do
    scan 0 "${token_scan[@]}"
    case $ITOTADORI_SCENARIO in
      prod-none) reason=no_pipeline ;;
      prod-stale) reason=different_commit ;;
      prod-other-ref) reason=different_ref ;;
      prod-wrong-job) reason=no_job ;;
      *) reason=${ITOTADORI_SCENARIO#prod-} ;;
    esac
    jq -e --arg reason "$reason" '.[0].stages | .PROD == {status:"unknown",reason:$reason}
      and .REF.status == "ok"' "$tmp/out" >/dev/null
    ok "$ITOTADORI_API_MODE does not confirm a deployment for $ITOTADORI_SCENARIO"
  done

  ITOTADORI_SCENARIO=prod-custom
  ITOTADORI_PROD_JOB='publish live' ITOTADORI_PROD_ENVIRONMENT='live/DE' scan 0 "${token_scan[@]}"
  jq -e '.[0].stages.PROD == {status:"ok",same_as:"REF"}' "$tmp/out" >/dev/null
  if [[ $ITOTADORI_API_MODE == graphql ]]; then grep -Fq 'GraphQL 1 | REST 0' "$tmp/err"
  else grep -Fq 'GraphQL 0 | REST 6' "$tmp/err"; fi
  ok "$ITOTADORI_API_MODE accepts an exact custom job and environment"

  for ITOTADORI_SCENARIO in prod-deploy-failed prod-failed prod-stale prod-other-env prod-wrong-job prod-other-ref prod-tag prod-none; do
    ITOTADORI_PROD_ENVIRONMENT=production scan 0 --package drupal/token
    case $ITOTADORI_SCENARIO in
      prod-deploy-failed|prod-failed) message='fehlgeschlagen' ;;
      prod-stale) message='anderer Commit' ;;
      prod-other-env) message='anderes Environment' ;;
      prod-wrong-job) message='Job fehlt' ;;
      prod-other-ref) message='anderer Branch' ;;
      prod-tag) message='Tag statt Branch' ;;
      prod-none) message='(Environment fehlt|kein Deployment)' ;;
    esac
    grep -Eq "$message$" "$tmp/out"
  done
  ok "$ITOTADORI_API_MODE requires matching deployment and job evidence in environment mode"

  GITLAB_PROJECTS="$alpha,bereich/team/zeta"
  ITOTADORI_SCENARIO=prod-denied
  scan 1 "${token_scan[@]}"
  jq -e 'length == 2 and .[0].stages.PROD.status == "unknown"
    and .[0].stages.REF.version == "1.15.0" and .[1].stages.PROD.same_as == "REF"' "$tmp/out" >/dev/null
  grep -q 'Scan unvollständig' "$tmp/err"
  ok "$ITOTADORI_API_MODE retains all lock data after denied access to CI"
  run_itotadori 1 doctor
  grep -Eq 'Lockdatei-Abfrage +OK' "$tmp/out"
  grep -Eq '^PROD +(Prüffehler|kein Zugriff)$' "$tmp/out"
  ok "$ITOTADORI_API_MODE doctor separates a failed PROD check from readable locks"
  GITLAB_PROJECTS=bereich/team/zeta

  ITOTADORI_SCENARIO=prod-branch
  ITOTADORI_BRANCHES=release/next ITOTADORI_STAGE_ABNAHME=release/next scan 0 "${token_scan[@]}"
  jq -e '.[0].stages | .ABNAHME.branch == "release/next" and .PROD.same_as == "ABNAHME"' "$tmp/out" >/dev/null
  ok "$ITOTADORI_API_MODE uses the configured last branch even when its path contains a slash"

  ITOTADORI_SCENARIO=ok
  run_itotadori 0 doctor
  grep -Eq '^PROD +wie REF$' "$tmp/out"
  ok "$ITOTADORI_API_MODE doctor includes the optional PROD check"

  GITLAB_PROJECTS=bereich/team/gesperrt
  ITOTADORI_SCENARIO=prod-manual
  run_itotadori 0 doctor --project "$GITLAB_URL/bereich/team/zeta.git"
  grep -Eq '^MAIN Branch +main · composer.lock lesbar$' "$tmp/out"
  grep -Eq '^CI Stage +main \(ci fehlt\)' "$tmp/out"
  grep -Eq '^PROD +manuell offen$' "$tmp/out"
  grep -Fq "Der manuelle Job wartet" "$tmp/out"
  grep -Eq '^Letzter erfolgreicher Job +anderer Commit$' "$tmp/out"
  for link in tree/ref commit/0000000000000000000000000000000000000004 blob/0000000000000000000000000000000000000004/composer.lock pipelines/44 jobs/55 jobs/50; do
    grep -Fq "$GITLAB_URL/bereich/team/zeta/-/$link" "$tmp/out"
  done
  if grep -Eq 'wie REF|gesperrt|/jobs/8[678]' "$tmp/out" "$ITOTADORI_REQUESTS"; then exit 1; fi
  ok "$ITOTADORI_API_MODE separates a manual job from an older success and links to the selected project"

  ITOTADORI_SCENARIO=prod-deploy-failed
  ITOTADORI_PROD_ENVIRONMENT=production run_itotadori 0 doctor --project bereich/team/zeta
  grep -Eq '^PROD +fehlgeschlagen$' "$tmp/out"
  grep -Eq '^Letzter Deployment-Versuch +failed$' "$tmp/out"
  grep -Eq '^Letztes erfolgreiches Deployment +anderer Commit$' "$tmp/out"
  grep -Fq '/-/deployments/66' "$tmp/out"
  grep -Fq '/-/deployments/60' "$tmp/out"
  if grep -Fq 'wie REF' "$tmp/out"; then exit 1; fi
  ok "$ITOTADORI_API_MODE keeps the latest failed deployment separate from the last success"

  ITOTADORI_SCENARIO=ok
  ITOTADORI_PROD_ENVIRONMENT=production run_itotadori 0 doctor --project bereich/team/zeta
  grep -Eq '^PROD +wie REF$' "$tmp/out"
  grep -Eq '^Letztes erfolgreiches Deployment +aktueller Commit$' "$tmp/out"
  if [[ $ITOTADORI_API_MODE == graphql ]]; then
    grep -Fq 'Gesamt 3 | GraphQL 3 | REST 0' "$tmp/err"
  else
    grep -Fq 'Gesamt 8 | GraphQL 0 | REST 8' "$tmp/err"
  fi
  ok "$ITOTADORI_API_MODE confirms matching evidence with one extra environment history request"

  ITOTADORI_SCENARIO=prod-none
  run_itotadori 0 doctor --project bereich/team/zeta
  grep -Eq '^PROD +keine Pipeline$' "$tmp/out"
  grep -Eq '^Letzter erfolgreicher Job +keiner gefunden$' "$tmp/out"
  ok "$ITOTADORI_API_MODE distinguishes a missing pipeline from an unsuccessful attempt"

  ITOTADORI_SCENARIO=history-page
  run_itotadori 0 doctor --project "$alpha"
  grep -Eq '^CI Stage +ci · composer.lock lesbar$' "$tmp/out"
  grep -Fq '/-/jobs/50' "$tmp/out"
  ok "$ITOTADORI_API_MODE follows history pages and reports an existing CI branch"

  ITOTADORI_SCENARIO=history-limit
  run_itotadori 0 doctor --project bereich/team/zeta
  grep -Fq 'begrenzt auf drei Seiten' "$tmp/out"
  ok "$ITOTADORI_API_MODE identifies a bounded history search"

  ITOTADORI_SCENARIO=history-time
  run_itotadori 0 doctor --project bereich/team/zeta
  grep -Fq '/-/jobs/47' "$tmp/out"
  grep -Eq '^PROD +widersprüchlich$' "$tmp/out"
  if grep -Fq 'wie REF' "$tmp/out"; then exit 1; fi
  ok "$ITOTADORI_API_MODE compares finish times instead of sorting successful manual jobs by ID"

  ITOTADORI_SCENARIO=history-denied
  run_itotadori 1 doctor --project bereich/team/zeta
  grep -Eq '^PROD-Historie +Abruf fehlgeschlagen$' "$tmp/out"
  grep -Eq '^Lockdatei-Abfrage +OK$' "$tmp/out"
  grep -Fq '/-/jobs/55' "$tmp/out"
  ok "$ITOTADORI_API_MODE reports a history error separately and keeps the current results"

  ITOTADORI_SCENARIO=master-only
  run_itotadori 0 doctor --project bereich/team/zeta
  grep -Eq '^MAIN Branch +master ' "$tmp/out"
  grep -Eq '^CI Stage +master ' "$tmp/out"
  grep -Fq '/-/commit/0000000000000000000000000000000000000006' "$tmp/out"
  ok "$ITOTADORI_API_MODE doctor shows the actual master commit behind MAIN and CI"
  GITLAB_PROJECTS=bereich/team/zeta
done

ITOTADORI_SCENARIO=history-unsupported
ITOTADORI_API_MODE=auto run_itotadori 0 doctor --project bereich/team/zeta
grep -Fq 'REST-Fallbacks 1 | Lockdateien 3' "$tmp/err"
grep -Fq '/projects/8/jobs?per_page=100&page=1' "$ITOTADORI_REQUESTS"
grep -Eq '^PROD +wie REF$' "$tmp/out"
grep -Eq '^Empfohlener API-Modus +auto \(REST für die Historie\)$' "$tmp/out"
ok 'auto retries just the history when GraphQL lacks the required fields'

ITOTADORI_SCENARIO=ok
scan 0 --package drupal/no-match --format json
[[ $(cat "$tmp/out") == '[]' ]]
if grep -Eq 'jobs|deployments|pipelines' "$ITOTADORI_REQUESTS"; then exit 1; fi
ok 'REST skips PROD calls for projects without matching package rows'

scan 0 --package drupal/no-match,drupal/admin_toolbar
[[ $(grep -c 'wie REF$' "$tmp/out") -eq 2 ]]
grep -Fq 'Gesamt 7 | GraphQL 0 | REST 7' "$tmp/err"
grep -Fq 'Treffer 0 | Ausgegebene Zeilen 2' "$tmp/err"
ok 'full table checks deployment once per project even when every REF package is absent'

ITOTADORI_SCENARIO=prod-page
scan 0 "${token_scan[@]}"
jq -e '.[0].stages.PROD.same_as == "REF"' "$tmp/out" >/dev/null
grep -Fq 'Gesamt 8 | GraphQL 0 | REST 8' "$tmp/err"
ok 'REST checks subsequent job pages and includes them in the request count'

for ITOTADORI_SCENARIO in prod-network prod-invalid; do
  scan 1 "${token_scan[@]}"
  jq -e '.[0].stages | .REF.status == "ok" and .PROD.status == "unknown"' "$tmp/out" >/dev/null
  ok "REST reports $ITOTADORI_SCENARIO without losing the REF version"
done
ITOTADORI_SCENARIO=missing-ref
scan 1 "${token_scan[@]}"
jq -e '.[0].stages | .REF.status == "missing_branch" and .PROD.status == "unknown"' "$tmp/out" >/dev/null
if grep -Eq 'jobs|deployments|pipelines' "$ITOTADORI_REQUESTS"; then exit 1; fi
ok 'no REST verification for a missing reference branch'

ITOTADORI_SCENARIO=prod-unsupported
ITOTADORI_API_MODE=graphql
scan 1 "${token_scan[@]}"
jq -e '.[0].stages | .REF.status == "ok" and .PROD.status == "unknown" and .PROD.reason == "unsupported"' "$tmp/out" >/dev/null
grep -Fq 'GraphQL 2 | REST 0' "$tmp/err"
ITOTADORI_API_MODE=auto
scan 0 "${token_scan[@]}"
jq -e '.[0].stages.PROD.same_as == "REF"' "$tmp/out" >/dev/null
grep -Fq 'GraphQL 1 | REST 7' "$tmp/err"
ok 'unsupported CI fields keep strict GraphQL read-only and trigger REST in auto'

ITOTADORI_PROD_JOB='' scan 2 "${token_scan[@]}"
[[ ! -s $ITOTADORI_REQUESTS ]]
ITOTADORI_STAGE_PROD=ref scan 2 "${token_scan[@]}"
[[ ! -s $ITOTADORI_REQUESTS ]]
scan 0 --file "$fixture" "${token_scan[@]}"
jq -e '.[0] | .version == "1.15.0" and (has("stages") | not)' "$tmp/out" >/dev/null
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'invalid PROD configuration fails before requests and local scans stay offline'

unset ITOTADORI_API_MODE
ITOTADORI_SCENARIO=custom
GITLAB_PROJECTS=bereich/team/zeta
printf 'ITOTADORI_BRANCHES=release/next\nITOTADORI_STAGE_ABNAHME=release/next\n' > "$config"
scan 0 "${token_scan[@]}"
jq -e '.[0].stages | keys == ["ABNAHME"] and .ABNAHME.version == "1.16.0-beta1"' "$tmp/out" >/dev/null
grep -Fq 'GraphQL 1 | REST 0' "$tmp/err"
ok 'existing .env defaults to auto and uses the configured branch and stage name'

export ITOTADORI_API_MODE
ITOTADORI_API_MODE=invalid
scan 2 "${token_scan[@]}"
grep -Fq 'ITOTADORI_API_MODE' "$tmp/err"
[[ ! -s $ITOTADORI_REQUESTS ]]
scan 0 --file "$fixture" "${token_scan[@]}"
grep -Fq 'Gesamt 0 | GraphQL 0 | REST 0' "$tmp/err"
ok 'invalid modes are rejected before a remote scan and ignored offline'

# shellcheck source=tests/cache.sh
source tests/cache.sh
# shellcheck source=tests/find.sh
source tests/find.sh
# shellcheck source=tests/grep.sh
source tests/grep.sh
# shellcheck source=tests/projects.sh
source tests/projects.sh
# shellcheck source=tests/versions.sh
source tests/versions.sh
# shellcheck source=tests/catalog.sh
source tests/catalog.sh
# shellcheck source=tests/csv.sh
source tests/csv.sh
# shellcheck source=tests/views.sh
source tests/views.sh
# shellcheck source=tests/branch-filter.sh
source tests/branch-filter.sh
# shellcheck source=tests/ref-history.sh
source tests/ref-history.sh
# shellcheck source=tests/perf-stats.sh
source tests/perf-stats.sh
# shellcheck source=tests/workers.sh
source tests/workers.sh
# shellcheck source=tests/performance-options.sh
source tests/performance-options.sh
# shellcheck source=tests/download.sh
source tests/download.sh
printf '%d checks passed\n' "$checks"
