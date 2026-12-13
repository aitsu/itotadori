#!/usr/bin/env bash
# Run file exports away from both the real project and the temporary checkout.
csv_dir="$tmp/csv"
mkdir "$csv_dir"
(
  cd "$csv_dir"
  lock='Köln; "West"  Nord.lock'
  cp "$ITOTADORI_FIXTURES/composer.lock" "$lock"
  scan 0 --file "$lock" --package drupal/token
  cp "$tmp/out" table
  scan 0 --file "$lock" --package drupal/token --csv-only
  printf '\357\273\277"Quelle";"Paket";"Lock-Version"\r\n"Köln; ""West""  Nord.lock";"drupal/token";"1.15.0"\r\n' > expected
  cmp expected "$tmp/out"
  [[ ! -e itotadori.csv && ! -s $ITOTADORI_REQUESTS ]]
  scan 0 --file "$lock" --package drupal/token --with-csv
  cmp table "$tmp/out"
  cmp expected itotadori.csv
  grep -Fq "$PWD/itotadori.csv" "$tmp/err"
  scan 0 --file "$lock" --package drupal/missing --csv-only
  grep -Fq ';"drupal/missing";"n/a"' "$tmp/out"
  scan 0 --file "$lock" --package drupal/missing --only-present --with-csv
  printf '\357\273\277"Quelle";"Paket";"Lock-Version"\r\n' > header
  cmp header itotadori.csv
  scan 1 --file "$ITOTADORI_FIXTURES/invalid.lock" --csv-only
  cmp header "$tmp/out"
  grep -Fq 'Scan unvollständig' "$tmp/err"
)
ok 'Excel exports preserve cells and table coverage, replace the working-directory CSV and support empty or incomplete scans'

(
  cd "$csv_dir"
  scan 2 --file "$ITOTADORI_FIXTURES/composer.lock" --csv-only --with-csv
  scan 2 --csv-only --format json
  scan 2 --format json --csv-only
  for command in projects doctor find grep; do run_itotadori 2 "$command" --csv-only; done
  scan 2 --file itotadori.csv --with-csv
  cmp header itotadori.csv
  mv itotadori.csv previous.csv
  mkdir itotadori.csv
  scan 2 --file "$ITOTADORI_FIXTURES/composer.lock" --with-csv
  [[ ! -s $ITOTADORI_REQUESTS ]]
)
ok 'conflicting output flags, unsupported commands and invalid CSV destinations fail before requests'

(
  cp tests/fixtures/legacy.env "$config"
  mkdir "$tmp/gitlab-csv"
  cd "$tmp/gitlab-csv"
  export GITLAB_PROJECTS=bereich/team/zeta GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
  export GITLAB_URL=https://gitlab.example.org/gitlab ITOTADORI_VERIFY_PROD=true ITOTADORI_SCENARIO=release-profile
  export ITOTADORI_PROJECT_INFO='[{"path":"bereich/team/zeta","name":"@Portal","client":"Büro; \"West\"  NRW"}]'
  flags=(--package drupal/token --constraint '^1' --with-project-info)
  for ITOTADORI_API_MODE in rest graphql; do
    export ITOTADORI_API_MODE
    scan 0 "${flags[@]}"
    cp "$tmp/out" table
    cp "$ITOTADORI_REQUESTS" requests
    scan 0 "${flags[@]}" --with-csv
    cmp table "$tmp/out"
    cmp requests "$ITOTADORI_REQUESTS"
    grep -Fq '"Bedingung";"MAIN Branch";"DEVELOPMENT Stage";"STAGING Stage";"RELEASE Stage";"PROD Stage"' itotadori.csv
    grep -Fq '"wie RELEASE [Treffer]"' itotadori.csv
    grep -Fq "\"'@Portal\";\"Büro; \"\"West\"\"  NRW\"" itotadori.csv
    scan 0 "${flags[@]}" --csv-only
    cmp itotadori.csv "$tmp/out"
    cmp requests "$ITOTADORI_REQUESTS"
    scan 0 "${flags[@]}" --format json --with-csv
    jq -e 'length == 1 and .[0].project_info.name == "@Portal"' "$tmp/out" >/dev/null
  done
)
ok 'REST and GraphQL export actual stage and PROD columns, constraints and metadata from a single scan'
