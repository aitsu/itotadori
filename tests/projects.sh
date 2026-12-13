#!/usr/bin/env bash
# Only synthetic, local metadata is used. Network calls go through the same request counter.
unset GITLAB_URL GITLAB_GROUP GITLAB_PROJECTS GITLAB_TOKEN ITOTADORI_PROJECT_INFO ITOTADORI_BRANCHES ITOTADORI_OPTIONAL_BRANCHES
ITOTADORI_SCENARIO=ok
cp tests/fixtures/projects.env "$config"
run_itotadori 0 projects --format json
jq -e 'map(.source) == ["bereich/team/gesperrt","bereich/team/sub/tiefer/alpha","bereich/team/zeta"]
  and .[0].project_info == null and .[2].project_info.name == "Bürgerportal"
  and .[2].project_info.developers == ["Ada Test","Sam Beispiel"]' "$tmp/out" >/dev/null
[[ ! -s $ITOTADORI_REQUESTS ]]
run_itotadori 0 projects --priority hoch --client 'Stadt Nord' --client 'Stadt Süd' --developer 'Ada Test'
grep -Fq 'Teamleitung' "$tmp/out"
grep -Fq 'Sam Beispiel' "$tmp/out"
[[ $(wc -l < "$tmp/out") -eq 2 && ! -s $ITOTADORI_REQUESTS ]]
ok 'offline project list combines fields, keeps unannotated selections, and renders roles without a token'

ITOTADORI_PROJECT_INFO='[{"path":"zeta","client":"Example City","order":"Legacy data"}]' run_itotadori 0 projects --client 'Example City' --format json
jq -e 'length == 1 and .[0].project_info == {client:"Example City"}' "$tmp/out" >/dev/null
ok 'legacy inline order is accepted and omitted from project metadata'

run_itotadori 0 projects --client 'Stadt' --format json
[[ $(cat "$tmp/out") == '[]' ]]
run_itotadori 0 projects --developer 'Mia Test' --format json
[[ $(cat "$tmp/out") == '[]' && ! -s $ITOTADORI_REQUESTS ]]
GITLAB_PROJECTS='' run_itotadori 0 projects --format json
jq -e 'map(.source) == ["bereich/team/sub/tiefer/alpha","bereich/team/zeta"]' "$tmp/out" >/dev/null
ITOTADORI_PROJECT_INFO='[]' run_itotadori 0 projects --format json
jq -e 'length == 3 and all(.[]; .project_info == null)' "$tmp/out" >/dev/null
ok 'exact filters distinguish substitutes from developers and a group-only local list uses known metadata'

export GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
for ITOTADORI_API_MODE in rest graphql; do
  run_itotadori 0 scan --client 'Stadt Nord' --package drupal/token --format json --with-project-info
  jq -e 'length == 1 and .[0].source == "bereich/team/zeta" and .[0].stages.MAIN.version == "1.16.0-beta1"
    and .[0].project_info.code == "Z" and .[0].project_info.substitutes == ["Mia Test"]' "$tmp/out" >/dev/null
  if [[ $ITOTADORI_API_MODE == graphql ]]; then grep -Fq 'Gesamt 1 | GraphQL 1 | REST 0' "$tmp/err"
  else grep -Fq 'Gesamt 5 | GraphQL 0 | REST 5' "$tmp/err"; fi
  cp "$ITOTADORI_REQUESTS" "$tmp/metadata-requests"
  run_itotadori 0 scan --developer 'Sam Beispiel' --package drupal/token --format json
  cmp "$ITOTADORI_REQUESTS" "$tmp/metadata-requests"
  jq -e 'length == 1 and (.[0] | has("project_info") | not)' "$tmp/out" >/dev/null
  run_itotadori 0 scan --client 'Stadt Süd' --priority hoch --format json
  [[ $(cat "$tmp/out") == '[]' && ! -s $ITOTADORI_REQUESTS ]]
  ok "$ITOTADORI_API_MODE filters configured projects before lookup and adds metadata only when requested"

  run_itotadori 0 scan --group bereich/team --priority normal --package drupal/token --with-project-info
  grep -Fq 'Kürzel' "$tmp/out"
  grep -Fq 'Stadt Süd' "$tmp/out"
  grep -Fq 'Projekte | Gesamt 1' "$tmp/err"
  if grep -Fq 'zeta' "$tmp/out" "$tmp/err"; then exit 1; fi
  if [[ $ITOTADORI_API_MODE == graphql ]]; then grep -Fq 'Gesamt 3 | GraphQL 3 | REST 0' "$tmp/err"
  else grep -Fq '/projects/21/' "$ITOTADORI_REQUESTS"; if grep -Fq '/projects/8/' "$ITOTADORI_REQUESTS"; then exit 1; fi; fi
  run_itotadori 0 scan --group andere/gruppe --priority hoch --format json
  [[ $(cat "$tmp/out") == '[]' && ! -s $ITOTADORI_REQUESTS ]]
  ok "$ITOTADORI_API_MODE retains group pagination and skips repository requests for nonmatching projects"

  run_itotadori 1 scan --with-project-info --include-missing --format json --package drupal/token
  jq -e 'length == 3 and any(.[]; .source == "bereich/team/gesperrt" and .project_info == null and
    .stages.MAIN.status == "unknown")' "$tmp/out" >/dev/null
  ok "$ITOTADORI_API_MODE preserves failed project rows and branch status when displaying project info"
done

ITOTADORI_API_MODE=auto ITOTADORI_SCENARIO=no-schema
run_itotadori 0 scan --group bereich/team --priority normal --format json --package drupal/token
jq -e 'map(.source) == ["bereich/team/sub/tiefer/alpha"]' "$tmp/out" >/dev/null
grep -Fq 'REST-Fallbacks 1' "$tmp/err"
ITOTADORI_SCENARIO=find-shared
run_itotadori 0 find --name open_sans.ttf --developer 'Sam Beispiel' --format json
jq -e 'length > 0 and all(.[]; .source == "bereich/team/zeta")' "$tmp/out" >/dev/null
ITOTADORI_SCENARIO=grep-ok
run_itotadori 0 grep --text 'fonts.googleapis.com' --name copy.scss --client 'Stadt Süd' --format json
jq -e 'length > 0 and all(.[]; .source == "bereich/team/sub/tiefer/alpha")' "$tmp/out" >/dev/null
ok 'filters remain active during API fallback and both repository search commands'

for invalid in '{' '[{"path":"zeta","client":123}]' '[{"path":"zeta","developers":"Ada"}]' \
    '[{"path":"zeta","typo":"secret-marker"}]' '[{"path":"zeta"},{"path":"bereich/team/zeta.git"}]' \
    '[{"path":"https://foreign.example/zeta"}]'; do
  ITOTADORI_PROJECT_INFO=$invalid run_itotadori 2 scan --priority hoch
  [[ ! -s $ITOTADORI_REQUESTS ]]
  grep -Fq 'ITOTADORI_PROJECT_INFO' "$tmp/err"
  if grep -Fq 'secret-marker' "$tmp/err"; then exit 1; fi
done
run_itotadori 2 projects --package drupal/token
run_itotadori 2 projects --client ' '
run_itotadori 2 scan --file "$fixture" --with-project-info
run_itotadori 2 scan --file "$fixture" --priority hoch
ITOTADORI_PROJECT_INFO='{' run_itotadori 0 scan --file "$fixture" --format json
[[ ! -s $ITOTADORI_REQUESTS ]]
ok 'metadata errors stop filtered lookups before requests and do not affect offline lockfile scans'
