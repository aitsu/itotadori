#!/usr/bin/env bash

# jq signals a fully rendered schema error with 22; the CLI uses 2 for setup errors.
catalog_join_error() {
  if [[ $1 == 22 ]]; then exit 2; fi
  die "$ITO_CATALOG_CHECK_PROJECT_ASSIGNMENTS_AND_FIELD_TYPES"
}

load_project_catalog() {
  local setting=$1 catalog_group=$2 path='' team_file clients_file builders_file builders_path=''
  # Reserve config/ and the legacy catalog directories for catalog paths.
  case "$setting" in
    *$'\n'*|*,*) ;;
    ./*.json|/*.json|config/*.json|config/*.yml|config/*.yaml|json/*.json|yml/*.json|./*.yml|./*.yaml|/*.yml|/*.yaml|yml/*.yml|yml/*.yaml) path=$setting ;;
    */*) ;;
    *.json|*.yml|*.yaml) path=$setting ;;
  esac
  read_setting builders_file ITOTADORI_BUILDERS_FILE ''
  if [[ -z $path ]]; then
    [[ -n $builders_file ]] || return 0
    load_catalog_companion builders "$builders_file" '' > "$work/builders"
    # Without a manifest, client/project keys cannot be mapped to GitLab paths.
    # Join only the shared builder settings; discovery still supplies the targets.
    jq -ce -L "$root/lib" --arg builders_file "$builders_path" 'include "catalog";
      builder_object([]) | builder_projects as $_assignments | del(.projects) as $shared
      | {projects:{}} | join_catalog({}; {}; $shared)
    ' "$work/builders" > "$work/catalog" || catalog_join_error "$?"
    return 0
  fi
  [[ $path == /* ]] || path=$root/$path
  read_catalog_document "$path" > "$work/catalog-input"
  jq -ce -L "$root/lib" 'include "catalog"; manifest' "$work/catalog-input" > "$work/manifest" ||
    die "$(printf "$ITO_CATALOG_CHECK_PROJECTS_AND_FILE_REFERENCES_IN_S" "$path")"
  read_setting team_file ITOTADORI_TEAM_MEMBERS_FILE ''
  read_setting clients_file ITOTADORI_CLIENTS_FILE ''
  load_catalog_companion team_members "$team_file" "${path%/*}" > "$work/team"
  load_catalog_companion clients "$clients_file" "${path%/*}" > "$work/clients"
  load_catalog_companion builders "$builders_file" "${path%/*}" > "$work/builders"
  jq -ce -L "$root/lib" --arg base "${gitlab_url%/}" --arg group "$catalog_group" --arg builders_file "$builders_path" \
    --slurpfile team "$work/team" --slurpfile clients "$work/clients" --slurpfile builders "$work/builders" '
    include "catalog"; include "projects";
    join_catalog($team[0]; $clients[0]; $builders[0])
    | .projects |= map(.path |= project_path($base; $group))
    | if (.projects | map(.path) | length != (unique | length)) then error($ENV.ITO_DUPLICATE_GITLAB_PATH) else . end
  ' "$work/manifest" > "$work/catalog" || catalog_join_error "$?"
  if [[ $projects == "$setting" && -z $selected_project ]]; then
    catalog_selection=true
    projects=$(jq -r '.projects[].path' "$work/catalog")
  fi
}

project_jobs() {
  local path=$1 defaults=$2
  if [[ -s $work/project-jobs ]]; then
    jq -c --arg path "$path" --argjson defaults "$defaults" '.[$path] // $defaults' "$work/project-jobs"
  else
    printf '%s\n' "$defaults"
  fi
}

prepare_catalog() {
  local catalog_group=$1 source_label=ITOTADORI_PROJECT_INFO metadata
  if [[ -f $work/manifest ]]; then source_label="$ITO_PROJECT_CATALOG"; fi
  # Read personal metadata on stdin. Never include a record in errors or API requests.
  if [[ -f $work/manifest ]]; then jq -c '[.projects[] | del(.jobs,.scan_plan)]' "$work/catalog"
  else read_setting metadata ITOTADORI_PROJECT_INFO ''; printf '%s' "$metadata"; fi | jq -Rsc -L "$root/lib" \
    --arg base "${gitlab_url%/}" --arg group "$catalog_group" --arg criteria "$project_filters" \
    'include "projects"; project_catalog($base; $group; $criteria)' > "$work/project-info" 2>/dev/null ||
    die "$(printf "$ITO_INVALID_PROJECT_METADATA" "$source_label")"
}

prepare_targets() {
  if ! jq -nr -L "$root/lib" --arg list "$projects" --arg base "${gitlab_url%/}" --arg group "$group" '
      include "projects"; $list | project_paths($base; $group)[] | [., @uri] | @tsv
    ' > "$work/targets" 2>/dev/null; then
    die "$ITO_INVALID_PROJECT_SELECTION"
  fi
}

filter_project_rows() {
  local rows=$1 path_column=$2
  [[ -n $project_filters ]] || return 0
  # Preserve invalid REST entries so existing diagnostics still report incomplete discovery.
  jq -Rr --argjson column "$path_column" --slurpfile info "$work/project-info" '
    select(. == "invalid" or (split("\t")[$column] as $path | $info[0] | has($path)))
  ' "$rows" > "$work/filtered-projects"
  mv "$work/filtered-projects" "$rows"
}

list_local_projects() {
  if [[ $projects == *[![:space:]]* ]]; then
    prepare_targets
    filter_project_rows "$work/targets" 0
  else
    jq -r --arg group "$group" 'keys[] | select($group == "" or startswith($group + "/")) | [., @uri] | @tsv' \
      "$work/project-info" > "$work/targets"
  fi
  jq -Rsr -L "$root/lib" --arg format "$format" --slurpfile info "$work/project-info" '
    include "projects"; include "format";
    split("\n") | map(select(length > 0) | split("\t")[0] | {source:., project_info:$info[0][.]})
    | if $format == "json" then . else
      [[$ENV.ITO_PROJECT,project_headers], (.[] | [.source, (.project_info | project_cells)])] | aligned_table end
  ' "$work/targets"
}
