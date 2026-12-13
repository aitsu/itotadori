#!/usr/bin/env bash
# Run through the same fixture checkout as the other integration tests.
for language in en de; do
  case $language in
    en) header=Source; summary=Summary; duplicate='Specify --file only once.'; help_text='Try it offline' ;;
    de) header=Quelle; summary=Zusammenfassung; duplicate='--file nur einmal angeben.'; help_text='Offline im Checkout' ;;
  esac
  run_itotadori 0 --lang "$language" scan --file "$fixture"
  grep -Eq "^$header +" "$tmp/out"
  grep -Fxq "$summary" "$tmp/err"
  run_itotadori 0 scan --file "$fixture" --lang "$language" --csv-only
  grep -Fq "\"$header\";" "$tmp/out"
  run_itotadori 0 scan --file "$fixture" --lang "$language" --format json
  cp "$tmp/out" "$tmp/$language.json"
  run_itotadori 2 scan --lang "$language" --file "$fixture" --file tests/fixtures/development.lock
  grep -Fq -- "$duplicate" "$tmp/err"
  [[ ! -s $tmp/out && ! -s $ITOTADORI_REQUESTS ]]
  "$cli" --lang "$language" --help > "$tmp/help"
  grep -Fq -- "$help_text" "$tmp/help"
done
cmp "$tmp/en.json" "$tmp/de.json"
ok 'both languages cover help, diagnostics, reports, statistics and CSV with identical JSON'

(
  unset ITOTADORI_LANG LC_ALL
  LC_MESSAGES=C "$cli" scan --file "$fixture" > "$tmp/out" 2>/dev/null
  grep -q '^Source ' "$tmp/out"
  LANG=de LC_MESSAGES=de "$cli" scan --file "$fixture" > "$tmp/out" 2>/dev/null
  grep -q '^Quelle ' "$tmp/out"
  printf "ITOTADORI_LANG='de'\n" > "$config"
  LC_ALL=C "$cli" scan --file "$fixture" > "$tmp/out" 2>/dev/null
  grep -q '^Quelle ' "$tmp/out"
  ITOTADORI_LANG=en "$cli" scan --file "$fixture" > "$tmp/out" 2>/dev/null
  grep -q '^Source ' "$tmp/out"
  ITOTADORI_LANG=en "$cli" scan --lang de --file "$fixture" > "$tmp/out" 2>/dev/null
  grep -q '^Quelle ' "$tmp/out"
  rm -- "$config"
)
ok 'CLI language overrides environment, checkout configuration and terminal locale'

(
  export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_GROUP=bereich/team
  ITOTADORI_EXPECTED_TOKEN="fixture-$RANDOM"
  export ITOTADORI_EXPECTED_TOKEN GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
  export ITOTADORI_SCENARIO=denied
  for language in en de; do
    run_itotadori 1 scan --lang "$language" --package drupal/admin_toolbar --format json --include-missing
    cp "$tmp/out" "$tmp/group-$language.json"
    run_itotadori 1 scan --lang "$language" --package drupal/admin_toolbar
    if [[ $language == en ]]; then
      grep -Fq 'Lockfile missing' "$tmp/out"
      grep -Fq 'Access denied' "$tmp/err"
      grep -Fq 'Compression | Responses' "$tmp/err"
    else
      grep -Fq 'Lockdatei fehlt' "$tmp/out"
      grep -Fq 'Zugriff verweigert' "$tmp/err"
      grep -Fq 'Kompression | Antworten' "$tmp/err"
    fi
  done
  cmp "$tmp/group-en.json" "$tmp/group-de.json"
)
ok 'partial GitLab scans localize evidence and transfer statistics while preserving JSON'
