#!/usr/bin/env bash
# Fixed upstream cases are distributed under licenses/composer-semver.txt.
: "${config:?}" "${fixture:?}" "${tmp:?}"
ref_cases=tests/fixtures/composer-semver-3.4.4.json
jq -e -L lib 'include "composer-version";
  all(.satisfies[]; . as [$version,$constraint,$expected] | ($version | cv_satisfies($constraint | cv_compile)) == $expected)
  and all(.normalize[]; . as [$raw,$expected] | ($raw | cv_normalize) == $expected)
  and all(.bounds[]; . as [$constraint,$bounds] | ($constraint | cv_compile) == [($bounds | map(cv_bound(.[0];.[1])))])
  and all(.invalid_constraints[]; (try cv_compile catch null) == null)
  and all(.invalid_versions[]; (try cv_normalize catch null) == null)
' "$ref_cases" >/dev/null
ok "$(jq 'map(length)|add' "$ref_cases") fixed upstream cases from composer/semver 3.4.4"

jq -ne -L lib 'include "composer-version"; all([
  ["dev-main","*",true], ["dev-main","v*",false], ["dev-main","^1",false],
  ["dev-main","!=dev-Main",true], ["dev-main","dev-main#abc123",true],
  ["1.2.x-dev","^1.2",true], ["2.0.0-beta10",">2.0.0-beta2",true],
  ["1.16.0-beta1","<1.16",false], ["1.16.0-beta1",">=1.16",true],
  ["0.0.4","^0.0.3",false], ["0.2.9","^0.2",true], ["0.3","^0.2",false],
  ["v1.9007199254740993.0","~1.9007199254740992.1",false],
  ["1.99999999999999999999","=1.9223372036854775807",true]
][]; . as [$version,$constraint,$expected] | ($version | cv_satisfies($constraint | cv_compile)) == $expected)' >/dev/null
ok 'development branches, prerelease boundaries and large numeric components follow Composer ordering'

export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_GROUP=bereich/team GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
export GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha,bereich/team/zeta ITOTADORI_API_MODE=rest ITOTADORI_SCENARIO
unset ITOTADORI_PACKAGES ITOTADORI_VERIFY_PROD ITOTADORI_BRANCHES ITOTADORI_OPTIONAL_BRANCHES ITOTADORI_CACHE ITOTADORI_CACHE_DIR
: > "$config"
scan 0 --file "$fixture" --package 'drupal/token:^1.15' --format json
jq -e 'length == 1 and .[0].constraint_status == "match" and .[0].version == "1.15.0"' "$tmp/out" >/dev/null
cp "$tmp/out" "$tmp/expected-filter"
scan 0 --file "$fixture" --package drupal/token --constraint '^1.15' --format json
cmp "$tmp/out" "$tmp/expected-filter"
scan 0 --file "$fixture" --package drupal/token --constraint '>1.15.0'
[[ $(wc -l < "$tmp/out") -eq 1 ]]
scan 0 --file "$fixture" --package 'drupal/token:>1.15.0' --format json
[[ $(cat "$tmp/out") == '[]' ]]
scan 0 --file "$fixture" --package 'drupal/token:>1.15.0' --include-missing
grep -Fq '1.15.0 [außerhalb]' "$tmp/out"
ok 'both filter syntaxes evaluate the original lock version and default to matches in table and JSON'

printf 'ITOTADORI_PACKAGES="\ndrupal/token:>=1.0, <1.16 || ^2\nexample/helper:^1\n"\n' > "$config"
scan 0 --file "$fixture" --env-package-list --package drupal/token_filter --constraint 'dev-main' --format json
jq -e 'map(.package) == ["drupal/token","drupal/token_filter","example/helper"] and all(.[]; .constraint_status == "match")
  and .[1].version == "dev-main" and .[1].composer_section == "packages-dev" and .[2].version == "v1.0.0"' "$tmp/out" >/dev/null
ITOTADORI_PACKAGES='example/helper:>2' scan 0 --file "$fixture" --env-package-list --format json
[[ $(cat "$tmp/out") == '[]' && ! -s $ITOTADORI_REQUESTS ]]
scan 0 --file "$fixture" --constraint '*' --format json
jq -e 'length == 2 and all(.[]; .package | startswith("drupal/"))' "$tmp/out" >/dev/null
scan 0 --file "$fixture" --package $'drupal/token:>=1,<2,\nexample/helper:^1' --format json
jq -e 'length == 2 and all(.[]; .constraint_status == "match")' "$tmp/out" >/dev/null
ok 'per-package constraints, AND commas, a global default and multiline .env selection compose offline'

for bad in '^2.*' '>1,,<2' '^1 ||' ' ' 'bogus'; do
  run_itotadori 2 scan --package drupal/token --constraint "$bad"
  [[ ! -s $ITOTADORI_REQUESTS ]]
done
run_itotadori 2 scan --package 'drupal/token:' --format json
run_itotadori 2 scan --package 'drupal/token:^1' --package 'drupal/token:^2'
ITOTADORI_PACKAGES='drupal/token:?' run_itotadori 2 scan --env-package-list
run_itotadori 2 doctor --constraint '^1'
run_itotadori 2 grep --constraint '^1' --text x
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'invalid or conflicting rules fail before any API request'

scan 1 --file "$tmp/missing-version-file" --package 'drupal/token:*' --include-missing --format json
jq -e 'length == 1 and .[0].constraint_status == "unknown" and .[0].status == "unknown"' "$tmp/out" >/dev/null
printf '{"packages":[{"name":"drupal/token","version":"broken-version","type":"drupal-module"}]}\n' > "$tmp/version.lock"
scan 1 --file "$tmp/version.lock" --package 'drupal/token:*' --package 'example/helper:*' --include-missing --format json
jq -e 'map(.constraint_status) == ["unknown","absent"] and .[0].version == "broken-version"' "$tmp/out" >/dev/null
ok 'missing packages, unreadable locks and unrecognizable locked versions stay distinguishable'

: > "$config"
for ITOTADORI_API_MODE in rest graphql; do
  ITOTADORI_SCENARIO=ok
  scan 0 --package drupal/token --format json
  cp "$ITOTADORI_REQUESTS" "$tmp/plain-requests"
  scan 0 --package 'drupal/token:~1.15.0' --format json
  cmp "$tmp/plain-requests" "$ITOTADORI_REQUESTS"
  jq -e 'length == 1 and (.[0] | .source == "bereich/team/sub/tiefer/alpha" and .constraint_status == "match"
    and .stages.MAIN.constraint_status == "match" and .stages.CI.constraint_status == "no_match"
    and .stages.CI.version == "1.16.0-beta1" and .stages.TEST.constraint_status == "absent")' "$tmp/out" >/dev/null
  scan 0 --package 'drupal/token:~1.15.0' --include-missing --format json
  jq -e 'length == 2 and .[1].constraint_status == "no_match" and .[1].stages.CI.same_as == "MAIN"
    and .[1].stages.CI.constraint_status == "no_match"' "$tmp/out" >/dev/null
  scan 0 --package 'drupal/token:^1' --with-project-info
  grep -Fq '1.15.0 [Treffer]' "$tmp/out"
  grep -Fq 'wie MAIN [Treffer]' "$tmp/out"
  grep -Fq 'Entwickelnde' "$tmp/out"
  ITOTADORI_VERIFY_PROD=true scan 0 --package 'drupal/token:^1' --format json
  jq -e 'all(.[]; .stages.PROD.same_as == "REF" and .stages.PROD.constraint_status == .stages.REF.constraint_status)' "$tmp/out" >/dev/null
  ITOTADORI_SCENARIO=ci-denied
  scan 1 --package 'drupal/token:>2' --include-missing --format json
  jq -e '.[0].constraint_status == "unknown" and .[0].stages.CI.constraint_status == "unknown"
    and .[0].stages.MAIN.constraint_status == "no_match"' "$tmp/out" >/dev/null
  grep -Fq 'Treffer 0 | Außerhalb 1 | Fehlt 0 | Unbekannt 1' "$tmp/err"
  ok "$ITOTADORI_API_MODE marks matches per branch, preserves fallback evidence and requests the same locks"
done
