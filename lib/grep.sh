#!/usr/bin/env bash

configure_grep() {
  if [[ -z $file_limit ]]; then read_setting file_limit ITOTADORI_GREP_MAX_FILE_BYTES 1048576; fi
  if [[ -z $total_limit ]]; then read_setting total_limit ITOTADORI_GREP_MAX_TOTAL_BYTES 20971520; fi
  local decimal='^(0|[1-9][0-9]{0,14})$'
  [[ $file_limit =~ $decimal && $total_limit =~ $decimal ]] ||
    die "$ITO_INVALID_GREP_LIMITS"
  command -v iconv >/dev/null || die "$ITO_GREP_REQUIRES_ICONV_FOR_UTF_8_VERIFICATION"
  select_blob_hash
  grep_reserved=0 grep_downloads=0 grep_reused=0 grep_binary=0 grep_limited=0
  grep_rest_only=false
}

# Read sizes in batches. Request text separately, only for budgeted, uncached blobs.
grep_graphql_request() {
  local paths=$1 fields=$2 context=$3
  jq -n --arg project "$source" --arg sha "$sha" --argjson paths "$paths" --arg fields "$fields" '{
    query:("query ItotadoriGrepBlobs($project: ID!, $sha: String!, $paths: [String!]!) {
      currentUser { id } project(fullPath: $project) { fullPath repository {
        grepBlobs: blobs(paths: $paths, ref: $sha, first: 100) { nodes { path oid size " + $fields + " } }
      } }
    }"), variables:{project:$project, sha:$sha, paths:$paths}
  }' > "$work/request"
  graphql_request
  case $gql_state in
    ok|partial) return 0 ;;
    unsupported|retry)
      if [[ $api_mode == auto && -n $repo ]]; then
        # Keep the discovered commit and prior hits when only the content API is incompatible.
        transport=rest
        if [[ $gql_state == unsupported ]]; then grep_rest_only=true; fi
        fallbacks=$((fallbacks + 1))
        printf "$ITO_S_S_READING_FILE_CONTENTS_OVER_REST" "$context" "$gql_reason" >&2
        return 1
      fi ;;
  esac
  problem "$context: $gql_reason."
  return 1
}

grep_graphql_metadata() {
  grep_graphql_request "$1" '' "$source ($sha)" || return 1
  jq -ce --arg project "$source" '
    select(.data.project.fullPath == $project)
    | (.errors // []) as $errors
    | .data.project.repository.grepBlobs.nodes | select(type == "array") | to_entries
    | map(.key as $index | select(all($errors[];
        .path[3] == "nodes" and (.path[4] | type) == "number" and .path[4] != $index)) | .value)
    | map(select(type == "object" and (.path | type == "string")))
    | group_by(.path) | map(select(length == 1) | .[0]) | INDEX(.[]; .path)
  ' "$work/body" > "$work/grep-meta" 2>/dev/null || { problem "$(printf "$ITO_S_S_INVALID_FILE_METADATA" "$source" "$sha")"; return 1; }
}

grep_rest_metadata() {
  local repo=$1 sha=$2 path_json=$3 label=$4 encoded
  encoded=$(jq -r '@uri' <<< "$path_json")
  if ! api_request rest "$repo/files/$encoded?ref=$sha" --head; then
    problem "$(printf "$ITO_S_NETWORK_OR_TRANSFER_ERROR_CURL_S" "$label" "$curl_status")"
    return 1
  fi
  if [[ $http_status != 200 ]]; then http_problem "$label"; return 1; fi
  awk '/^HTTP\// {id=size=""} {sub(/\r$/, "")}
    tolower($1) == "x-gitlab-blob-id:" {id=$2}
    tolower($1) == "x-gitlab-size:" {size=$2}
    END {print id, size}' "$work/headers" > "$work/grep-size"
}

grep_budget() {
  local size=$1 label=$2 reason=''
  if (( size > file_limit )); then reason="$(printf "$ITO_FILE_LIMIT_S_B" "$file_limit")"
  elif (( size > total_limit - grep_reserved )); then reason="$(printf "$ITO_REMAINING_BUDGET_S_B" "$((total_limit - grep_reserved))")"; fi
  if [[ -n $reason ]]; then
    grep_limited=$((grep_limited + 1))
    problem "$(printf "$ITO_S_SKIPPED_S_B_S" "$label" "$size" "$reason")"
    return 1
  fi
  # Reserve the original size even for a failed or partial transfer.
  grep_reserved=$((grep_reserved + size))
  grep_downloads=$((grep_downloads + 1))
}

grep_download() {
  grep_budget "$size" "$label" || return 1
  if [[ $transport == graphql ]]; then
    if grep_graphql_request "[$path_json]" rawTextBlob "$label"; then
      if [[ $gql_state != ok ]] || ! jq -ec --arg project "$source" --argjson path "$path_json" --arg oid "$oid" \
          --arg size "$size" 'select(.data.project.fullPath == $project) | .data.project.repository.grepBlobs.nodes
          | select(type == "array" and length == 1) | .[0]
          | select(.path == $path and .oid == $oid and (.size | tostring) == $size and has("rawTextBlob"))
          | select(.rawTextBlob == null or (.rawTextBlob | type == "string"))' "$work/body" > "$work/grep-node"; then
        problem "$(printf "$ITO_S_INCOMPLETE_OR_UNREADABLE_FILE_CONTENT" "$label")"
        return 1
      fi
      if jq -e '.rawTextBlob == null' "$work/grep-node" >/dev/null; then binary=true
      else jq -j '.rawTextBlob' "$work/grep-node" > "$work/grep-blob"; fi
      return 0
    fi
    [[ $transport == rest ]] || return 1
    grep_budget "$size" "$label" || return 1
  fi
  api_get "$repo/blobs/$oid/raw" "$label" || return 1
  if [[ $http_status != 200 ]]; then http_problem "$label"; return 1; fi
  mv "$work/body" "$work/grep-blob"
}

grep_file() {
  local oid size entry binary=false
  if [[ $transport == rest ]]; then grep_rest_metadata "$repo" "$sha" "$path_json" "$label" || return 0
  else
    jq -r --argjson path "$path_json" '.[$path] | [.oid, .size] | map(tostring) | @tsv' "$work/grep-meta" > "$work/grep-size"
  fi
  read -r oid size < "$work/grep-size"
  if ! valid_oid "$oid" || [[ ! $size =~ ^(0|[1-9][0-9]{0,14})$ ]]; then
    problem "$(printf "$ITO_S_MISSING_OR_INVALID_BLOB_ID_OR_FILE_SIZE" "$label")"
    return
  fi
  entry="$memo/$oid-$size"
  if [[ -f $entry.lines || -f $entry.binary ]]; then
    grep_reused=$((grep_reused + 1))
  elif (( size == 0 )); then
    : > "$work/grep-blob"
    if ! cache_verify "$oid" "$work/grep-blob"; then problem "$(printf "$ITO_S_INVALID_BLOB_ID_FOR_AN_EMPTY_FILE" "$label")"; return; fi
    : > "$entry.lines"
  else
    grep_download || return 0
    if [[ $binary == false ]]; then
      if [[ $(wc -c < "$work/grep-blob") -ne $size ]] || ! cache_verify "$oid" "$work/grep-blob"; then
        problem "$(printf "$ITO_S_CONTENT_DOES_NOT_MATCH_SIZE_OR_BLOB_ID" "$label")"
        return
      fi
      if ! iconv -f UTF-8 -t UTF-8 "$work/grep-blob" 2>/dev/null | cmp -s "$work/grep-blob" - ||
          ! LC_ALL=C tr -d '\000-\010\013\014\016-\037\177' < "$work/grep-blob" | cmp -s "$work/grep-blob" -; then
        binary=true
      fi
    fi
    if [[ $binary == true ]]; then : > "$entry.binary"
    else
      if ! jq -Rn -L "$root/lib" --arg text "$search_text" --argjson ignore "$ignore_case" '
        include "find"; ($text | split("") | map(regex_char) | join("")) as $pattern
        | foreach inputs as $line (0; .+1;
            select($line | if $ignore then test($pattern;"i") else contains($text) end))
      ' < "$work/grep-blob" > "$work/grep-lines" 2>/dev/null; then
        problem "$(printf "$ITO_S_COULD_NOT_SEARCH_THE_COMPLETE_TEXT" "$label")"
        return
      fi
      mv "$work/grep-lines" "$entry.lines"
    fi
  fi
  if [[ ${download_state:-} == capture ]]; then
    if ! download_tool alias "$source" "$sha" "$path_json" "GET $repo/blobs/$oid/raw" "$size"; then
      problem "$label: $ITO_DOWNLOAD_WRITE"
      return
    fi
  fi
  if [[ -f $entry.binary ]]; then
    grep_binary=$((grep_binary + 1))
    printf "$ITO_S_SKIPPING_BINARY_OR_NON_UTF_8_FILE" "$label" >&2
  else
    jq -c --arg source "$source" --argjson path "$path_json" --argjson branches "$branches" '
      . as $line | $branches[] | {source:$source, branch:., path:$path, line:$line}
    ' "$entry.lines" >> "$work/project-matches"
  fi
}

grep_project() {
  local source=$1 repo=$2 transport=rest batch sha branches paths path_json label context id memo
  if [[ -z $repo ]]; then
    transport=graphql
    id=$(jq -r -L "$root/lib" 'include "evidence"; .data.project.id | git_id // empty' "$work/bundle")
    if [[ -n $id ]]; then
      repo="$api/projects/$id/repository"
      if [[ $grep_rest_only == true ]]; then transport=rest; fi
    fi
  fi
  # Store only line numbers or binary markers, scoped to this project and this run.
  memo=$(mktemp -d "$work/grep.XXXXXXXX")
  while IFS= read -r batch; do
    sha=$(jq -r '.sha' <<< "$batch")
    branches=$(jq -c '.branches' <<< "$batch")
    paths=$(jq -c '.paths' <<< "$batch")
    context="$source ($(jq -r 'join(", ")' <<< "$branches"))"
    if [[ $transport == graphql ]] && ! grep_graphql_metadata "$paths"; then
      [[ $transport == rest ]] || continue
    fi
    jq -c '.[]' <<< "$paths" > "$work/grep-paths"
    while IFS= read -r path_json; do
      label="$context $path_json"
      grep_file
    done < "$work/grep-paths"
  done < "$work/grep-batches"
}
