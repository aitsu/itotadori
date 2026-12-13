#!/usr/bin/env bash
# Tree searches must succeed independently of the lock cache and deployment checks.
printf 'ITOTADORI_CACHE=true\nITOTADORI_CACHE_DIR=relative\nITOTADORI_VERIFY_PROD=true\nITOTADORI_PROD_JOB=\nITOTADORI_STAGE_OLD=unused\n' > "$config"
export GITLAB_GROUP=bereich/team GITLAB_PROJECTS=bereich/team/zeta
unset ITOTADORI_BRANCHES ITOTADORI_OPTIONAL_BRANCHES ITOTADORI_VERIFY_PROD
args=(--name 'open_sans.*' --name '*.woff2,open_sans.ttf' --format json)
for ITOTADORI_API_MODE in rest graphql; do
  ITOTADORI_SCENARIO=find-shared
  run_itotadori 0 find --name open_sans.ttf --format json
  jq -e 'length == 6 and all(.[]; .path | endswith("/open_sans.ttf"))
    and (map(.branch) | unique) == ["main","ref","test"]' "$tmp/out" >/dev/null
  cp "$ITOTADORI_REQUESTS" "$tmp/single-pattern"
  run_itotadori 0 find "${args[@]}"
  cmp "$tmp/single-pattern" "$ITOTADORI_REQUESTS"
  jq -e 'length == 19 and . == unique_by(.source,.branch,.path)
    and all(.[]; .source == "bereich/team/zeta" and (keys == ["branch","path","source"]))
    and any(.[]; .path == "test-only.woff2" and .branch == "test")
    and all(.[]; .path | (contains("directory.woff2") or contains("vendor.woff2")) | not)' "$tmp/out" >/dev/null
  if [[ $ITOTADORI_API_MODE == rest ]]; then
    cp "$tmp/out" "$tmp/rest-find"
    grep -Fq 'Baumseiten angefragt 6' "$tmp/err"
    if grep -Eq '/(raw|jobs|pipelines|files|deployments|archive|blobs)([/?]|$)' "$ITOTADORI_REQUESTS"; then exit 1; fi
  else
    cmp "$tmp/out" "$tmp/rest-find"
    grep -Fq 'Baumseiten angefragt 5' "$tmp/err"
  fi
  ok "$ITOTADORI_API_MODE searches all patterns in the same paginated trees and labels shared commits per real branch"

  run_itotadori 0 find --name 'OPEN_SANS.?tf,*.woff2' --ignore-case --path './WEB/FONTS/' --format json
  jq -e 'length == 15 and all(.[]; .path | startswith("web/fonts/"))
    and any(.[]; .path == "web/fonts/Open_Sans.WOFF2")' "$tmp/out" >/dev/null
  run_itotadori 0 find --name 'icon+[1].woff2' --path web/fonts --format json
  jq -e 'length == 3 and all(.[]; .path == "web/fonts/icon+[1].woff2")' "$tmp/out" >/dev/null
  run_itotadori 0 find --name '?.woff2' --path 'web/Schrift & Bild' --format json
  jq -e 'length == 3 and all(.[]; .path == "web/Schrift & Bild/Ä.woff2")' "$tmp/out" >/dev/null
  ok "$ITOTADORI_API_MODE handles case, Unicode, literal regex punctuation and exact directory boundaries"

  run_itotadori 0 find --name '*' --path absent --format json
  [[ $(cat "$tmp/out") == '[]' ]]
  grep -Fq 'Dateitreffer 0' "$tmp/err"
  run_itotadori 0 find --name 'nowhere.woff2'
  grep -Eq '^Projekt +Branch +Dateipfad$' "$tmp/out"
  [[ $(wc -l < "$tmp/out") -eq 1 ]]
  ok "$ITOTADORI_API_MODE returns an empty JSON array or table for an absent directory or name"

  ITOTADORI_SCENARIO=master-only
  run_itotadori 0 find --project zeta --name open_sans.ttf --path web/fonts --format json
  jq -e 'map(.branch) == ["master","ref","test"]' "$tmp/out" >/dev/null
  ITOTADORI_SCENARIO=ok
  run_itotadori 0 find --project bereich/team/sub/tiefer/alpha --name open_sans.ttf --path web/fonts --format json
  jq -e 'map(.branch) == ["ci","main","ref","test"] and all(.[]; .source | endswith("/alpha"))' "$tmp/out" >/dev/null
  ok "$ITOTADORI_API_MODE resolves master, real CI branches and project selection without stage aliases"

  ITOTADORI_SCENARIO=find-empty
  run_itotadori 0 find --name '*' --format json
  [[ $(cat "$tmp/out") == '[]' ]]
  grep -Fq 'Baumseiten angefragt 0' "$tmp/err"
  ITOTADORI_SCENARIO=missing-ref
  run_itotadori 1 find --name open_sans.ttf --path web/fonts --format json
  jq -e 'map(.branch) == ["main","test"]' "$tmp/out" >/dev/null
  grep -Fq 'Branch ref fehlt' "$tmp/err"
  ok "$ITOTADORI_API_MODE distinguishes empty repositories and missing required branches"

  for ITOTADORI_SCENARIO in find-bad-page find-denied; do
    run_itotadori 1 find "${args[@]}"
    jq -e 'any(.[]; .branch == "test" and .path == "web/fonts/open_sans.ttf")
      and (any(.[]; .path == "test-only.woff2") | not) and any(.[]; .branch == "ref")' "$tmp/out" >/dev/null
    grep -Fq 'Dateisuche unvollständig' "$tmp/err"
  done
  ITOTADORI_SCENARIO=find-cycle
  run_itotadori 1 find --name '*.woff2' --format json
  [[ $(wc -l < "$ITOTADORI_REQUESTS") -lt 12 ]]
  ok "$ITOTADORI_API_MODE stops on invalid pages and pagination cycles while retaining verified matches"
done

ITOTADORI_SCENARIO=find-group
ITOTADORI_API_MODE=rest
run_itotadori 1 find --group bereich/team --name open_sans.ttf --path web/fonts --format json
jq -e '(map(.source) | unique) == ["bereich/team/ohne-lock","bereich/team/sub/tiefer/alpha","bereich/team/zeta"]' "$tmp/out" >/dev/null
grep -Fq 'Zugriff verweigert' "$tmp/err"
ok 'REST group discovery continues across pages and searches projects without composer.lock'
ITOTADORI_API_MODE=graphql
run_itotadori 0 find --group bereich/team --name open_sans.ttf --path web/fonts --format json
jq -e '(map(.source) | unique) == ["bereich/team/sub/tiefer/alpha","bereich/team/zeta"]' "$tmp/out" >/dev/null
ok 'GraphQL searches nested projects across group discovery pages'
ITOTADORI_SCENARIO=find-head-denied
run_itotadori 1 find --name open_sans.ttf --path web/fonts --format json
jq -e 'map(.branch) == ["ref","test"]' "$tmp/out" >/dev/null
grep -Fq 'Commit-ID nicht lesbar' "$tmp/err"
ok 'an unreadable branch head cannot produce matches or activate a fallback branch'

ITOTADORI_SCENARIO=find-old
ITOTADORI_API_MODE=auto
run_itotadori 0 find --name open_sans.ttf --path web/fonts --format json
jq -e 'length == 3' "$tmp/out" >/dev/null
grep -Fq 'REST-Fallbacks 1' "$tmp/err"
ITOTADORI_API_MODE=graphql
run_itotadori 1 find --name open_sans.ttf --format json
[[ $(cat "$tmp/out") == '[]' ]]
grep -Fq 'REST 0' "$tmp/err"
ok 'auto can recover using REST and strict GraphQL stays on its selected API'

ITOTADORI_SCENARIO=find-network
ITOTADORI_API_MODE=rest
run_itotadori 1 find --name '*.woff2' --format json
jq -e 'length > 0 and all(.[]; .branch != "test")' "$tmp/out" >/dev/null
grep -Fq 'Netzwerkfehler 1' "$tmp/err"
ok 'a tree network error marks the result incomplete and preserves other branches'

ITOTADORI_SCENARIO=ok
run_itotadori 0 find --name '*' --path absent/child --format json
[[ $(cat "$tmp/out") == '[]' ]]
if grep -Fq 'recursive=true&per_page' "$ITOTADORI_REQUESTS"; then exit 1; fi
ITOTADORI_SCENARIO=find-masked
run_itotadori 1 find --name '*' --path web/fonts --format json
grep -Fq 'Verzeichnis web/fonts ist vorhanden, aber nicht abrufbar' "$tmp/err"
ok 'REST checks only parent listings to distinguish absent directories from masked access'

for bad in /absolute ../outside web//fonts; do
  run_itotadori 2 find --name '*' --path "$bad"
  [[ ! -s $ITOTADORI_REQUESTS ]]
done
run_itotadori 2 find
run_itotadori 2 find --name 'a,,b'
run_itotadori 2 find --name dir/file
run_itotadori 2 find --name '*' --package drupal/token
run_itotadori 2 scan --ignore-case --file "$fixture"
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'invalid paths, patterns and options are rejected before contacting GitLab'
