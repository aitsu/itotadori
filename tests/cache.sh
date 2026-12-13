#!/usr/bin/env bash
# Integration checks using the isolated CLI and request recorder from run.sh.
GITLAB_PROJECTS=bereich/team/zeta
ITOTADORI_SCENARIO=ok
printf 'ITOTADORI_CACHE=true\nITOTADORI_CACHE_DIR="%s"\n' "$tmp/cache area" > "$config"
cache_files="$tmp/cache area/blobs-v1"
[[ $("$cli" cache status) == *'Lockdateien 0 | Inhalt 0 B' && ! -d $cache_files ]]
for ITOTADORI_API_MODE in graphql rest; do
  "$cli" cache clear >/dev/null
  ITOTADORI_SCENARIO=ok
  scan 0 --no-cache "${token_scan[@]}"
  cp "$tmp/out" "$tmp/direct"
  scan 0 "${token_scan[@]}"
  cmp "$tmp/direct" "$tmp/out"
  grep -Fq 'Treffer 2 | Inhaltsabrufe 1 | Wiederverwendet 404 B' "$tmp/err"
  [[ $("$cli" cache status) == *'Lockdateien 1 | Inhalt 202 B' ]]
  scan 0 "${token_scan[@]}"
  cmp "$tmp/direct" "$tmp/out"
  grep -Fq 'Treffer 3 | Inhaltsabrufe 0 | Wiederverwendet 606 B' "$tmp/err"
  if [[ $ITOTADORI_API_MODE == graphql ]]; then grep -Fq 'Gesamt 1 | GraphQL 1 | REST 0' "$tmp/err"
  else grep -Fq 'Gesamt 5 | GraphQL 0 | REST 5' "$tmp/err"; fi
  ok "$ITOTADORI_API_MODE shares an identical blob across three branches and serves all three on the next scan"

  scan 0 --package drupal/missing --format json --include-missing
  jq -e '.[0].stages | all(.[]; .status == "missing_package")' "$tmp/out" >/dev/null
  grep -Fq 'Inhaltsabrufe 0' "$tmp/err"
  ITOTADORI_SCENARIO=cache-change
  scan 0 "${token_scan[@]}"
  jq -e '.[0].stages | .MAIN.status == "missing_package" and .REF.version == "1.16.0-beta1"' "$tmp/out" >/dev/null
  grep -Fq 'Treffer 2 | Inhaltsabrufe 1' "$tmp/err"
  ok "$ITOTADORI_API_MODE reuses raw bytes for different package filters and downloads just the changed blob"

  ITOTADORI_SCENARIO=main-denied
  scan 1 "${token_scan[@]}"
  jq -e '.[0].stages | .MAIN.status == "unknown" and .REF.status == "ok"' "$tmp/out" >/dev/null
  ok "$ITOTADORI_API_MODE honours denied access even when the branch content is cached"

  ITOTADORI_SCENARIO=ok
  printf 'damaged\n' > "$cache_files/blob-af0ca67e8e9792e9ed297a4041682897f7917629.lock"
  scan 0 "${token_scan[@]}"
  cmp "$tmp/direct" "$tmp/out"
  cmp tests/fixtures/development.lock "$cache_files/blob-af0ca67e8e9792e9ed297a4041682897f7917629.lock"
  grep -Fq 'Inhaltsabrufe 1' "$tmp/err"
  ok "$ITOTADORI_API_MODE repairs a corrupted entry using verified original bytes"

  ITOTADORI_SCENARIO=cache-old
  scan 0 "${token_scan[@]}"
  cmp "$tmp/direct" "$tmp/out"
  ok "$ITOTADORI_API_MODE reads lock contents directly on instances without blob metadata"
done

ITOTADORI_API_MODE=rest
ITOTADORI_SCENARIO=cache-sha256
scan 0 "${token_scan[@]}"
scan 0 "${token_scan[@]}"
grep -Fq 'Treffer 3 | Inhaltsabrufe 0' "$tmp/err"
ok 'REST supports Git SHA-256 repositories'

ITOTADORI_API_MODE=graphql
GITLAB_PROJECTS=bereich/team/sub/tiefer/alpha
ITOTADORI_SCENARIO=ok
"$cli" cache clear >/dev/null
scan 0 --no-cache --format json
cp "$tmp/out" "$tmp/direct"
scan 0 --format json
cmp "$tmp/direct" "$tmp/out"
grep -Fq 'Treffer 1 | Inhaltsabrufe 3' "$tmp/err"
grep -Fq 'Gesamt 2 | GraphQL 2 | REST 0' "$tmp/err"
ITOTADORI_API_MODE=rest
scan 0 --format json
cmp "$tmp/direct" "$tmp/out"
grep -Fq 'Treffer 4 | Inhaltsabrufe 0' "$tmp/err"
ok 'GraphQL batches distinct misses at pinned commits and REST reuses its verified cache'
ITOTADORI_API_MODE=graphql
ITOTADORI_VERIFY_PROD=true run_itotadori 0 doctor --project "$GITLAB_PROJECTS"
grep -Fq 'wie REF' "$tmp/out"
grep -Fq 'Treffer 4 | Inhaltsabrufe 0' "$tmp/err"
ok 'a warm doctor run still verifies current deployment evidence'

GITLAB_PROJECTS=bereich/team/zeta
for ITOTADORI_API_MODE in graphql rest; do
  "$cli" cache clear >/dev/null
  if [[ $ITOTADORI_API_MODE == graphql ]]; then ITOTADORI_SCENARIO=cache-mismatch; else ITOTADORI_SCENARIO=cache-bad-id; fi
  scan 1 "${token_scan[@]}" --include-missing
  jq -e '.[0].stages.REF.status == "unknown"' "$tmp/out" >/dev/null
  [[ $("$cli" cache status) == *'Lockdateien 0 | Inhalt 0 B' ]]
  ok "$ITOTADORI_API_MODE rejects and never persists a mismatched blob"
done

ITOTADORI_API_MODE=graphql
ITOTADORI_SCENARIO=cache-compression
scan 0 --no-cache "${token_scan[@]}"
LC_ALL=C awk '
  function bytes(value, unit) {return unit == "kB" ? value * 1000 : value}
  /^Kompression / {
    wire = bytes($7, $8); decoded = bytes($11, $12); difference = bytes($15, $16)
    error_bytes = decoded - wire - difference
    ok = ($4 == 1 && wire > 0 && decoded > wire && error_bytes >= -10 && error_bytes <= 10)
  }
  END {exit !ok}' "$tmp/err"
ITOTADORI_HTTP_COMPRESSION=false scan 0 --no-cache "${token_scan[@]}"
grep -Fq 'Kompression | Antworten 0 | Übertragen 0 B | Entpackt 0 B | Differenz 0 B' "$tmp/err"
ok 'HTTP compression is negotiated by default and the measured byte difference honours the opt-out'

ITOTADORI_SCENARIO=ok
GITLAB_PROJECTS=$(for ((i=1; i<=25; i++)); do printf 'bereich/team/site-%02d\n' "$i"; done)
scan 0 --cache "${token_scan[@]}"
grep -Fq 'Gesamt 26 | GraphQL 26 | REST 0' "$tmp/err"
grep -Fq 'Treffer 74 | Inhaltsabrufe 1 | Wiederverwendet 26.12 kB' "$tmp/err"
scan 0 --cache "${token_scan[@]}"
grep -Fq 'Gesamt 25 | GraphQL 25 | REST 0' "$tmp/err"
grep -Fq 'Treffer 75 | Inhaltsabrufe 0 | Wiederverwendet 26.48 kB' "$tmp/err"
jq -e 'length == 25 and all(.[]; .stages.REF.version == "1.15.0")' "$tmp/out" >/dev/null
ok '25 projects share one download on the first scan and reuse 75 locks on the second'

touch "$cache_files/keep.lock" "$cache_files/blob-invalid.lock"
if grep -RFq "$ITOTADORI_EXPECTED_TOKEN" "$cache_files"; then exit 1; fi
[[ $("$cli" cache clear) == *'Lockdateien entfernt 1' ]]
[[ -f $cache_files/keep.lock && -f $cache_files/blob-invalid.lock ]]
[[ $("$cli" cache status) == *'Lockdateien 0 | Inhalt 0 B' ]]
ok 'cache management preserves unrelated files and cached blobs contain no API credentials'

ITOTADORI_CACHE_DIR=relative scan 2 --cache "${token_scan[@]}"
[[ ! -s $ITOTADORI_REQUESTS ]]
ITOTADORI_HTTP_COMPRESSION=invalid scan 2 "${token_scan[@]}"
[[ ! -s $ITOTADORI_REQUESTS ]]
ITOTADORI_CACHE_DIR=relative scan 0 --cache --file "$fixture" "${token_scan[@]}"
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'invalid cache settings fail before any request and local scans stay offline'
