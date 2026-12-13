#!/usr/bin/env bash

configure_find() {
  [[ -n $name_args ]] || die "$ITO_FIND_REQUIRES_AT_LEAST_ONE_NAME_PATTERN"
  [[ $search_path != /* ]] || die "$ITO_PATH_REQUIRES_A_REPOSITORY_RELATIVE_DIRECTORY"
  search_path=${search_path#./}
  search_path=${search_path%/}
  if [[ $search_path == . ]]; then search_path=''; fi
  case "/$search_path/" in
    //) ;;
    *//*|*/../*|*/./*|*[[:cntrl:]]*) die "$ITO_PATH_REQUIRES_A_REPOSITORY_RELATIVE_DIRECTORY" ;;
  esac
  find_filters=$(jq -cn -L "$root/lib" --arg names "$name_args" --arg dir "$search_path" \
    --argjson ignore "$ignore_case" 'include "find"; find_filters($names; $dir; $ignore)' 2>/dev/null) ||
    die "$ITO_INVALID_FILENAME_PATTERN"
  # Git treats directory names as case-sensitive. Match their case locally from root.
  tree_directory=$search_path
  if [[ $ignore_case == true ]]; then tree_directory=''; fi
}

find_graphql_project() {
  local source=$1
  # Names establish existence. A missing or denied head on an existing branch is an error.
  jq -c -L "$root/lib" --slurpfile names "$work/names" --slurpfile columns "$work/columns" '
    include "branches"; include "evidence";
    ($columns[0] | requested_branches | to_entries[]) as $ref
    | select($names | index($ref.value))
    | ("head" + ($ref.key | tostring)) as $alias
    | {name:$ref.value, sha:(if any(.errors[]?; .path[2] == $alias) then null
      else .data.project.repository[$alias].sha | if sha then . else null end end)}
  ' "$work/bundle" > "$work/refs"
  plan_branches true
  find_project_trees "$source" "" true
}

find_project_trees() {
  local source=$1 repo=$2 inventory_complete=$3 branch sha optional branches context
  : > "$work/project-matches"
  if [[ $action == grep ]]; then : > "$work/grep-batches"; fi
  while IFS=$'\t' read -r _ branch sha optional; do
    case $sha in
      '?') problem "$(printf "$ITO_S_S_CANNOT_READ_COMMIT_ID" "$source" "$branch")" ;;
      -) if [[ $optional == false && $inventory_complete == true ]]; then problem "$(printf "$ITO_S_BRANCH_S_IS_MISSING" "$source" "$branch")"; fi ;;
    esac
  done < "$work/plan"
  # Read each commit only once within this project, then label every actual branch.
  jq -Rnr '[inputs | split("\t") | select(.[2] != "-" and .[2] != "?")]
    | group_by(.[2])[] | .[0][2] + "\t" + (map(.[1]) | unique | tojson)' < "$work/plan" > "$work/trees"
  while IFS=$'\t' read -r sha branches; do
    : > "$work/matching-paths"
    context="$source ($(jq -r 'join(", ")' <<< "$branches"))"
    if [[ -n $repo ]]; then
      find_rest_tree "$repo" "$sha" "$context"
    else
      find_graphql_tree "$source" "$sha" "$context"
      if [[ $retry_rest == true ]]; then return; fi
    fi
    if [[ $action == grep ]]; then
      jq -cs --arg sha "$sha" --argjson branches "$branches" '
        unique | range(0;length;50) as $n | {sha:$sha, branches:$branches, paths:.[$n:$n+50]}
      ' "$work/matching-paths" >> "$work/grep-batches"
    else
      jq -c --arg source "$source" --argjson branches "$branches" '
        . as $path | $branches[] | {source:$source, branch:., path:$path}
      ' "$work/matching-paths" >> "$work/project-matches"
    fi
  done < "$work/trees"
  if [[ $action == grep && -s $work/grep-batches ]]; then grep_project "$source" "$repo"; fi
  cat "$work/project-matches" >> "$work/data"
  project_count=$((project_count + 1))
}

find_graphql_request() {
  # GitLab wraps each Gitaly page (up to 100 entries) in a single Tree node.
  jq -n --arg project "$1" --arg sha "$2" --arg directory "$3" --arg after "$4" '{
    query:"query ItotadoriFindTree($project: ID!, $sha: String!, $directory: String!, $after: String) {
      currentUser { id } project(fullPath: $project) { repository {
        paginatedTree(ref: $sha, path: $directory, recursive: true, first: 1, after: $after) {
          nodes { blobs(first: 100) { nodes { path } pageInfo { hasNextPage } } }
          pageInfo { hasNextPage endCursor }
        }
      } }
    }",
    variables:{project:$project, sha:$sha, directory:$directory, after:(if $after == "" then null else $after end)}
  }' > "$work/request"
  graphql_request
}

find_read_page() {
  local context=$1 protocol=$2 missing_dir=${3:-}
  if ! jq -cs -L "$root/lib" --arg protocol "$protocol" --argjson filters "$find_filters" --arg missing "$missing_dir" '
      include "find"; if length != 1 then error("expected one tree page")
      else .[0] | find_page($protocol; $filters; $missing) end
    ' "$work/body" > "$work/tree-page" 2>/dev/null; then
    problem "$(printf "$ITO_S_INVALID_OR_INCOMPLETE_TREE_PAGE" "$context")"
    return 1
  fi
  jq -c '.files[]' "$work/tree-page" >> "$work/matching-paths"
}

find_rest_tree() {
  local repo=$1 sha=$2 context=$3 directory=$tree_directory page=1
  local path_query='' encoded count marker recursive=true missing_dir=''
  : > "$work/cursors"
  while [[ -n $page ]]; do
    tree_requests=$((tree_requests + 1))
    if [[ $page == 1 ]]; then
      path_query=''
      if [[ -n $directory ]]; then
        encoded=$(jq -nr --arg path "$directory" '$path | @uri')
        path_query="&path=$encoded"
      fi
    fi
    api_get "$repo/tree?ref=$sha&recursive=$recursive$path_query&per_page=100&page=$page" "$context" || return 0
    if [[ $http_status == 404 && -n $directory && $page == 1 ]]; then
      # A scoped 404 may mean absence or masked access. Check a readable parent's immediate children.
      recursive=false
      missing_dir=$directory
      case $directory in */*) directory=${directory%/*} ;; *) directory='' ;; esac
      continue
    fi
    if [[ $http_status != 200 ]]; then http_problem "$(printf "$ITO_S_FILE_TREE" "$context")"; return; fi
    find_read_page "$context" rest "$missing_dir" || return 0
    if [[ -n $missing_dir ]] && jq -e '.listed' "$work/tree-page" >/dev/null; then
      problem "$(printf "$ITO_S_DIRECTORY_S_EXISTS_BUT_CANNOT_BE_RETRIEVED_HTTP_404" "$context" "$missing_dir")"
      return
    fi
    marker=$(jq -c '.first' "$work/tree-page")
    if [[ $marker != null ]] && grep -Fqx -- "$marker" "$work/cursors"; then
      problem "$(printf "$ITO_S_REPEATED_TREE_PAGE" "$context")"
      return
    fi
    printf '%s\n' "$marker" >> "$work/cursors"
    count=$(jq '.count' "$work/tree-page")
    if ! page=$(next_page "$page" "$count"); then problem "$(printf "$ITO_S_INVALID_TREE_PAGINATION" "$context")"; return; fi
  done
}

find_graphql_tree() {
  local source=$1 sha=$2 context=$3 cursor=''
  : > "$work/cursors"
  while :; do
    tree_requests=$((tree_requests + 1))
    find_graphql_request "$source" "$sha" "$tree_directory" "$cursor"
    if [[ $gql_state != ok ]]; then graphql_failure "$context"; return; fi
    find_read_page "$context" graphql || return 0
    cursor=$(jq -r '.next' "$work/tree-page")
    [[ -n $cursor ]] || break
    if grep -Fqx -- "$cursor" "$work/cursors"; then problem "$(printf "$ITO_S_REPEATED_TREE_CURSOR" "$context")"; return; fi
    printf '%s\n' "$cursor" >> "$work/cursors"
  done
}

find_report() {
  jq -s 'unique_by(.source, .branch, .path, .line)' "$work/data" > "$work/report"
  if [[ $format == json ]]; then cat "$work/report"
  else
    jq -r -L "$root/lib" --arg action "$action" 'include "format"; [
      [$ENV.ITO_PROJECT,"Branch",$ENV.ITO_FILE_PATH,(if $action == "grep" then $ENV.ITO_LINE else empty end)],
      (.[] | [.source,.branch,.path,(.line // empty | tostring)] |
        map(if test("[[:cntrl:]]") then @json else . end))
    ] | aligned_table' "$work/report"
  fi
  local label="$ITO_FILE_MATCHES"
  if [[ $action == grep ]]; then label="$ITO_LINE_MATCHES"; fi
  printf "$ITO_SUMMARY_S_D" "$label" "$(jq 'length' "$work/report")" >&2
  if (( incomplete )); then printf "$ITO_ITOTADORI_FILE_SEARCH_INCOMPLETE" >&2; fi
}
