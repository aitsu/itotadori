#!/usr/bin/env bash
# Validate synthetic builders through the CLI and the same preflight used by scans.
(
  dir="$tmp/checkout/config/stage-validation"
  mkdir -p "$dir"
  export GITLAB_URL=https://gitlab.example.org/gitlab GITLAB_GROUP=bereich/team GITLAB_TOKEN="$ITOTADORI_EXPECTED_TOKEN"
  export GITLAB_PROJECTS=./config/stage-validation/projects.json ITOTADORI_BUILDERS_FILE=''
  export ITOTADORI_TEAM_MEMBERS_FILE='' ITOTADORI_CLIENTS_FILE=''
  cat > "$dir/projects.json" <<'JSON'
{
  "files": {"builders":"from-manifest.json"},
  "projects": {
    "Example City (Portal)": {"path":"bereich/team/zeta"},
    "Example City (Intranet)": {"path":"bereich/team/sub/tiefer/alpha"},
    "Example City (Archive)": {"path":"bereich/team/archive"}
  }
}
JSON
  cat > "$tmp/valid-builders.json" <<'JSON'
{
  "stages": {
    "CI": {"source_branch":"main", "job":"deploy-example-ci"},
    "TEST": {"source_branch":"test", "job":"deploy-example-test"},
    "REF": {"source_branch":"ref", "job":"deploy-example-ref"},
    "PROD": {"source_branch":"ref", "job":"deploy-example-prod"}
  },
  "profiles": {
    "EXTERNAL": {
      "stages": {
        "CI": {"source_branch":"main", "job":"deploy-example-ci"},
        "TEST": {"source_branch":"test", "job":"deploy-example-test"}
      },
      "branches": ["main","test"]
    }
  },
  "projects": {
    "Example City (Intranet)": {"profile":"EXTERNAL"},
    "Example City (Archive)": {"stages":{"CI":null,"REF":{"job":"deploy-archive-ref"}}}
  }
}
JSON
  builders="$dir/from-manifest.json"
  cp "$tmp/valid-builders.json" "$builders"
  run_itotadori 0 projects --format json
  jq -e 'length == 3' "$tmp/out" >/dev/null
  [[ ! -s $ITOTADORI_REQUESTS ]]

  invalid_doctor() {
    local lang=$1 field=$2 label=$3 filename=$4
    shift 4
    run_itotadori 2 --lang "$lang" doctor
    [[ ! -s $tmp/out && ! -s $ITOTADORI_REQUESTS ]]
    grep -Fq -- "$label: $field" "$tmp/err"
    grep -Fq -- "stage-validation/$filename" "$tmp/err"
    local message
    for message in "$@"; do grep -Fiq -- "$message" "$tmp/err"; done
    if grep -Fq 'synthetic-private-marker' "$tmp/err"; then
      printf 'Catalog diagnostics exposed a configured value.\n' >&2
      exit 1
    fi
  }

  # Confirm manifest path resolution, localized guidance and null vs missing.
  jq '.stages.PROD.source_branch = null' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor de stages.PROD.source_branch Pfad from-manifest.json 'Ungültige Stage-Definition' 'Datei:' 'Erwartet: nicht leere Zeichenkette' 'Erhalten: null' 'Quellbranch'
  invalid_doctor en stages.PROD.source_branch Path from-manifest.json 'Invalid stage definition' 'File:' 'Expected: non-empty string' 'Received: null' 'source branch'
  jq 'del(.stages.PROD.source_branch)' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor en stages.PROD.source_branch Path from-manifest.json 'Received: missing'
  jq '.stages.PROD.job = ""' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor de stages.PROD.job Pfad from-manifest.json 'Erhalten: leere Zeichenkette'
  jq '.stages.PROD.job = []' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor en stages.PROD.job Path from-manifest.json 'Received: array'
  jq '.stages.PROD.job = ["ship",false]' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor en 'stages.PROD.job[1]' Path from-manifest.json 'Received: boolean'
  jq '.profiles["EXTERNAL"].branches[1] = 123' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor en 'profiles.EXTERNAL.branches[1]' Path from-manifest.json 'Expected: non-empty string' 'Received: number'
  jq '.profiles["EXTERNAL"].branches = ["main","main"]' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor en 'profiles.EXTERNAL.branches' Path from-manifest.json 'Expected: unique branch names' 'duplicate'
  jq '.stages.TEST.job = " synthetic-private-marker"' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor en stages.TEST.job Path from-manifest.json 'Expected: non-empty string' 'whitespace'
  jq '.projects["Example City (Intranet)"].profile = "synthetic-private-marker"' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor en 'projects["Example City (Intranet)"].profile' Path from-manifest.json 'Expected: existing profile name' 'Received: unknown profile'
  jq '.projects["Example City (Archive)"].stages.REF.job = {"value":"synthetic-private-marker"}' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor en 'projects["Example City (Archive)"].stages.REF.job' Path from-manifest.json 'Expected: non-empty string' 'Received: object'

  # An invalid override used to reach jq's object addition and expose raw values.
  jq '.projects["Example City (Archive)"].stages.REF = "synthetic-private-marker"' "$tmp/valid-builders.json" > "$builders"
  invalid_doctor en 'projects["Example City (Archive)"].stages.REF' Path from-manifest.json 'Received: string'

  # A repeated key is lost in ordinary JSON parsing. Group alternate names in one array.
  printf '%s\n' '{"stages":{"PROD":{"source_branch":"ref","job":"ship","job":"ship-old"}}}' > "$builders"
  for lang in en de; do
    run_itotadori 2 --lang "$lang" doctor
    grep -Fq '"job": ["deploy-prod", "deploy-production"]' "$tmp/err"
    grep -Fq 'from-manifest.json' "$tmp/err"
    [[ ! -s $ITOTADORI_REQUESTS ]]
  done
  jq '.stages.PROD.job = ["ship","ship-old"]' "$tmp/valid-builders.json" > "$builders"
  run_itotadori 0 projects --format json
  [[ ! -s $ITOTADORI_REQUESTS ]]

  # Entire null stages disable deployments in both default and named scan models.
  disabled_stage_scan() {
    GITLAB_PROJECTS=./config/stage-validation/projects.json scan 0 --view stages --stages REF,PROD --include-missing --format json
    jq -e '. == []' "$tmp/out" >/dev/null
    grep -Fq 'REF nicht konfiguriert | Projekte 3' "$tmp/err"
    grep -Fq 'PROD nicht konfiguriert | Projekte 3' "$tmp/err"
    [[ ! -s $ITOTADORI_REQUESTS ]]
  }
  jq '.stages += {REF:null, PROD:null}
    | .profiles["EXTERNAL"].stages += {REF:null, PROD:null}
    | .profiles["EXTERNAL"].branches += ["ref","prod"]
    | del(.projects["Example City (Archive)"])' "$tmp/valid-builders.json" > "$builders"
  disabled_stage_scan

  # A standalone override must name the actual builders file rather than the manifest.
  export GITLAB_PROJECTS='' ITOTADORI_BUILDERS_FILE=./config/stage-validation/group.json
  jq '.stages.PROD.source_branch = ["synthetic-private-marker"]' "$tmp/valid-builders.json" > "$dir/group.json"
  invalid_doctor en stages.PROD.source_branch Path group.json 'Received: array'

  # Exercise each installed YAML backend. A quoted "null" is a literal branch or job name.
  for backend in ruby python3; do
    (
      if [[ $backend == ruby ]]; then
        ruby -rpsych -rjson -e '' 2>/dev/null || exit 0
      else
        python3 -c 'import yaml' 2>/dev/null || exit 0
        mkdir "$dir/python-backend"
        printf '#!/bin/sh\nexit 1\n' > "$dir/python-backend/ruby"
        chmod +x "$dir/python-backend/ruby"
        export PATH="$dir/python-backend:$PATH"
      fi
      export ITOTADORI_BUILDERS_FILE=./config/stage-validation/group.yml
      printf 'stages:\n  PROD: {source_branch: null, job: deploy-example-prod}\n' > "$dir/group.yml"
      invalid_doctor en stages.PROD.source_branch Path group.yml 'Received: null'
      printf 'stages:\n  PROD: {source_branch: "null", job: "null"}\n' > "$dir/group.yml"
      run_itotadori 0 projects --format json
      [[ ! -s $ITOTADORI_REQUESTS ]]
      cat > "$dir/group.yml" <<'YAML'
stages: {CI: {source_branch: main, job: deploy-ci}, REF: null, PROD: null}
profiles:
  EXTERNAL:
    branches: [ci, test, ref, prod]
    stages: {CI: {source_branch: ci, job: deploy-ci}, TEST: {source_branch: test, job: deploy-test}, REF: null, PROD: null}
projects:
  "Example City (Intranet)": {profile: EXTERNAL}
YAML
      disabled_stage_scan
    )
  done
)
ok 'doctor validates shared and per-project stage models, reports localized field paths and safe value types before GitLab'
