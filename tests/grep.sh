#!/usr/bin/env bash
# Run through the actual CLI with private temporary configuration and a socket-free API.
printf 'ITOTADORI_CACHE=true\nITOTADORI_CACHE_DIR=relative\nITOTADORI_VERIFY_PROD=true\nITOTADORI_PROD_JOB=\n' > "$config"
export GITLAB_GROUP=bereich/team GITLAB_PROJECTS=bereich/team/zeta
unset ITOTADORI_BRANCHES ITOTADORI_OPTIONAL_BRANCHES ITOTADORI_VERIFY_PROD ITOTADORI_GREP_MAX_FILE_BYTES ITOTADORI_GREP_MAX_TOTAL_BYTES
args=(--text fonts.googleapis.com --name '*.css,*.scss,*.twig' --path web/themes --format json)
for ITOTADORI_API_MODE in rest graphql; do
  ITOTADORI_SCENARIO=grep-ok
  run_itotadori 0 grep "${args[@]}"
  jq -e 'length == 13 and . == unique_by(.source,.branch,.path,.line) and
    all(.[]; keys == ["branch","line","path","source"] and .source == "bereich/team/zeta" and
      (if (.path | endswith(".twig")) then .branch == "test" and .line == 2
       else (.path | endswith("Hot & cold.css") or endswith("copy.scss")) and (.line == 2 or .line == 5) end)) and
    (map(.branch) | unique) == ["main","ref","test"]' "$tmp/out" >/dev/null
  if grep -Fq 'private-fixture-marker' "$tmp/out" "$tmp/err"; then exit 1; fi
  grep -Fq 'Inhaltsabrufe 4 | Dafür angesetzt 484 B' "$tmp/err"
  if [[ $ITOTADORI_API_MODE == rest ]]; then cp "$tmp/out" "$tmp/rest-grep"
  else cmp "$tmp/rest-grep" "$tmp/out"; fi
  ok "$ITOTADORI_API_MODE returns literal line numbers, reads shared contents once and omits binary and empty files"

  run_itotadori 0 grep --text 'FONTS.GOOGLEAPIS.COM' --path WEB/THEMES --name '*.CSS,*.SCSS,*.TWIG' --ignore-case --format json
  jq -e 'length == 19 and all(.[]; .line != 4)' "$tmp/out" >/dev/null
  ok "$ITOTADORI_API_MODE applies ignore-case to text, paths and filenames and escapes regex punctuation"

  run_itotadori 0 grep --text absent --name '*.missing' --format json
  [[ $(cat "$tmp/out") == '[]' ]]
  grep -Fq 'Inhaltsabrufe 0' "$tmp/err"
  run_itotadori 0 grep --text absent --name '*.twig' --format json
  [[ $(cat "$tmp/out") == '[]' ]]
  ok "$ITOTADORI_API_MODE returns an empty result with and without eligible text files"

  run_itotadori 1 grep "${args[@]}" --max-file-bytes 161 --max-total-bytes 203
  jq -e 'length == 12' "$tmp/out" >/dev/null
  grep -Fq 'Dateigrenze 161 B' "$tmp/err"
  grep -Fq 'Restbudget 15 B' "$tmp/err"
  grep -Fq 'Inhaltsabrufe 2 | Dafür angesetzt 188 B' "$tmp/err"
  ok "$ITOTADORI_API_MODE skips files over either byte limit and retains the verified hits"

  ITOTADORI_SCENARIO=grep-denied
  run_itotadori 1 grep "${args[@]}"
  jq -e 'length == 7 and all(.[]; .path | endswith("copy.scss") | not)' "$tmp/out" >/dev/null
  grep -Fq 'copy.scss' "$tmp/err"
  ok "$ITOTADORI_API_MODE requires readable path metadata even when an identical blob was already searched"

  ITOTADORI_SCENARIO=grep-truncated
  run_itotadori 1 grep "${args[@]}"
  jq -e 'length == 12 and all(.[]; .path | endswith(".twig") | not)' "$tmp/out" >/dev/null
  grep -Fq 'Dateiinhalt passt nicht zu Größe oder Blob-ID' "$tmp/err"
  ok "$ITOTADORI_API_MODE reports corrupt content and keeps results from the remaining files"

  ITOTADORI_SCENARIO=grep-bad-size
  run_itotadori 1 grep "${args[@]}"
  jq -e 'length == 12 and all(.[]; .path | endswith(".twig") | not)' "$tmp/out" >/dev/null
  grep -Fq 'Blob-ID oder Dateigröße fehlt oder ist ungültig' "$tmp/err"
  grep -Fq 'Inhaltsabrufe 3' "$tmp/err"
  ok "$ITOTADORI_API_MODE preserves other hits and never fetches a file with unverified size"
done

ITOTADORI_API_MODE=auto
for ITOTADORI_SCENARIO in grep-old grep-old-content; do
  run_itotadori 0 grep "${args[@]}"
  cmp "$tmp/rest-grep" "$tmp/out"
  grep -Fq 'REST-Fallbacks 1' "$tmp/err"
  if grep -F '/api/v4/' "$ITOTADORI_REQUESTS" | grep -Eq '/(tree|branches|pipelines|jobs)[?/]' ; then exit 1; fi
done
ITOTADORI_API_MODE=graphql
run_itotadori 1 grep --text abc --name '*.twig' --format json
[[ $(cat "$tmp/out") == '[]' ]]
grep -Fq 'REST 0' "$tmp/err"
ok 'auto can recover content via REST without re-reading trees and strict GraphQL stays on GraphQL'

ITOTADORI_API_MODE=rest ITOTADORI_SCENARIO=grep-ok
printf 'ITOTADORI_GREP_MAX_FILE_BYTES=1\nITOTADORI_GREP_MAX_TOTAL_BYTES=0\n' > "$config"
run_itotadori 1 grep --text 'fonts.googleapis.com' --path web/themes --format json
grep -Fq 'Inhaltsabrufe 0' "$tmp/err"
export ITOTADORI_GREP_MAX_FILE_BYTES=161
run_itotadori 0 grep --text 'fonts.googleapis.com' --name copy.scss --max-total-bytes 161
grep -Eq 'Projekt +Branch +Dateipfad +Zeile' "$tmp/out"
grep -Fq 'Zeilentreffer 6' "$tmp/err"
ok '.env limits, environment and CLI overrides work in order and table output labels line numbers'

GITLAB_PROJECTS='bereich/team/zeta,bereich/team/sub/tiefer/alpha'
run_itotadori 1 grep --text 'fonts.googleapis.com' --name copy.scss --max-total-bytes 161 --format json
jq -e 'length > 0 and (map(.source) | unique | length) == 1' "$tmp/out" >/dev/null
grep -Fq 'Inhaltsabrufe 1 | Dafür angesetzt 161 B' "$tmp/err"
ok 'the total budget is shared across projects and content reuse is scoped to one project'

for bad in -1 03 1MiB; do
  run_itotadori 2 grep --text literal --max-file-bytes "$bad"
  [[ ! -s $ITOTADORI_REQUESTS ]]
done
run_itotadori 2 grep --name '*.css'
run_itotadori 2 grep --text $'two\nlines'
run_itotadori 2 grep --text literal --file "$fixture"
run_itotadori 2 find --name '*.css' --max-total-bytes 0
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'invalid limits, multiline text and incompatible arguments fail before requests'
