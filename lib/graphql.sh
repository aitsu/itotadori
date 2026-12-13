#!/usr/bin/env bash
# Sourced by bin/itotadori. Requests and response bodies stay in the private work directory.

graphql_request() {
  gql_state=ok
  gql_reason=''
  retry_rest=false
  if [[ -f ${scan_work:-$work}/no-graphql-endpoint ]]; then
    IFS= read -r http_status < "${scan_work:-$work}/no-graphql-endpoint"
    gql_state=unsupported
    gql_reason="GraphQL HTTP $http_status"
    return 0
  fi
  if ! api_request graphql "${gitlab_url%/}/api/graphql"; then
    gql_state=failed
    gql_reason="$(printf "$ITO_NETWORK_OR_TRANSFER_ERROR_CURL_S" "$curl_status")"
    return
  fi
  case $http_status in
    200) ;;
    405|501)
      gql_state=unsupported
      printf '%s\n' "$http_status" > "$work/endpoint-status"
      mv "$work/endpoint-status" "${scan_work:-$work}/no-graphql-endpoint"
      ;;
    400|404|415|422) gql_state=unsupported ;;
    413) gql_state=retry ;;
    *) gql_state=failed ;;
  esac
  if [[ $gql_state != ok ]]; then
    case $http_status in
      401|403) gql_reason="$(printf "$ITO_ACCESS_DENIED_HTTP_S" "$http_status")" ;;
      *) gql_reason="GraphQL HTTP $http_status" ;;
    esac
    return
  fi
  # HTTP 200 can carry field errors alongside usable data. Never log the server's
  # message: it may contain query fragments or other sensitive information.
  if ! gql_state=$(jq -sr --argjson bundled "${gql_bundled_jobs:-false}" '
    if length != 1 or (.[0] | type) != "object" then "invalid"
    else .[0] |
      if (.errors // [] | type) != "array" then "invalid"
      elif any(.errors[]?; (.extensions.code // "" | test("undefinedField|argumentNotAccepted|missingRequiredArguments|GRAPHQL_VALIDATION_FAILED|unknownType|variableMismatch"))
                or (.message // "" | test("doesn.t exist on type|unknown argument|doesn.t accept argument|complexity|cannot query field"; "i")))
      then "unsupported"
      elif any(.errors[]?; (.message // "" | test("size limit exceeded|too large"; "i"))) then "retry"
      elif (.data.currentUser.id // null) == null then "auth"
      elif (.errors | length) == 0 then "ok"
      elif all(.errors[]; .path[0:2] == ["project","prod"] or
               (.path[0:2] == ["project","jobs"] and ($ARGS.named.bundled // false)) or
               (.path[0:2] == ["project","repository"] and
                (.path[2] // "" | test("^((lock|head)[0-9]+|prodHead|grepBlobs)$")))) then "partial"
      else "failed" end
    end
  ' "$work/body" 2>/dev/null); then gql_state=invalid; fi
  case $gql_state in
    ok) return 0 ;;
    unsupported) gql_reason="$ITO_GRAPHQL_QUERY_UNSUPPORTED_BY_THIS_INSTANCE" ;;
    invalid) gql_state=unsupported; gql_reason="$ITO_INVALID_GRAPHQL_RESPONSE" ;;
    retry) gql_reason="$ITO_GRAPHQL_SIZE_LIMIT_REACHED" ;;
    auth) gql_state=failed; gql_reason="$ITO_GRAPHQL_AUTHENTICATION_FAILED" ;;
    *) gql_reason="$ITO_GRAPHQL_QUERY_OR_ACCESS_ERROR" ;;
  esac
  printf '0 G %s\n' "$transfer_id" >> "$lane_file"
  graphql_errors=$((graphql_errors + 1))
}

# Only explicit size/complexity responses justify resending a smaller batch.
graphql_over_limit() {
  [[ $gql_state == retry ]] || { [[ $http_status == 200 && $gql_state == unsupported ]] &&
    jq -e 'any(.errors[]?; (.message // "") | test("complexity";"i"))' "$work/body" >/dev/null 2>&1; }
}

# Cache only schema errors attributable to the named field in this operation.
# Authorization, proxy limits and partial responses are project-specific.
graphql_missing_field() {
  [[ $http_status == 200 && $gql_state == unsupported ]] &&
    jq -e --arg fields "$1" 'any(.errors[]?;
      ((.extensions.code == "undefinedField") and (.extensions.fieldName // "" | test("^(" + $fields + ")$")))
      or ((.message // "") | test("(field [\u0027\"](" + $fields + ")[\u0027\"] doesn.t exist on type|cannot query field [\u0027\"](" + $fields + ")[\u0027\"] on type)";"i")))' \
      "$work/body" >/dev/null 2>&1
}

graphql_failure() {
  local context=$1
  if [[ $api_mode == auto && ( $gql_state == unsupported || $gql_state == retry ) ]]; then
    if [[ $gql_state == unsupported ]]; then active_api=rest; fi
    retry_rest=true
    fallbacks=$((fallbacks + 1))
    printf "$ITO_S_S_SWITCHING_TO_REST" "$context" "$gql_reason" >&2
  else
    problem "$context: $gql_reason."
  fi
}

graphql_group() {
  local cursor='' next page=1
  : > "$work/targets"
  # Finish discovery before scanning. A fallback on page N cannot duplicate rows.
  while :; do
    [[ $quiet == true ]] || printf "$ITO_LOADING_PROJECTS_IN_GROUP_S_PAGE_S" "$group" "$page" >&2
    jq -n --arg group "$group" --arg cursor "$cursor" '{
      query: "query ItotadoriGroup($path: ID!, $after: String) { currentUser { id } group(fullPath: $path) { fullPath projects(includeSubgroups: true, first: 100, after: $after) { nodes { fullPath } pageInfo { hasNextPage endCursor } } } }",
      variables: {path: $group, after: (if $cursor == "" then null else $cursor end)}
    }' > "$work/request"
    graphql_request
    if [[ $gql_state != ok ]]; then
      graphql_failure "$(printf "$ITO_S_PAGE_S" "$group" "$page")"
      break
    fi
    if ! jq -er '.data.group | (.fullPath | type == "string" and length > 0)
        and (.projects.nodes | type == "array" and all(.[]; .fullPath | type == "string" and length > 0))
        and (.projects.pageInfo | (.hasNextPage | type == "boolean")
          and (.hasNextPage == false or (.endCursor | type == "string" and length > 0)))' \
        "$work/body" >/dev/null 2>&1; then
      problem "$(printf "$ITO_S_ACCESS_DENIED_OR_INVALID_GRAPHQL_PROJECT_LIST" "$group")"
      break
    fi
    jq -r '.data.group | (.fullPath + "/") as $prefix | .projects.nodes[].fullPath
      | select(startswith($prefix)) | [., @uri] | @tsv' "$work/body" >> "$work/targets"
    if [[ $action == doctor && -s $work/targets ]]; then break; fi
    next=$(jq -r '.data.group.projects.pageInfo | if .hasNextPage then .endCursor else "" end' "$work/body")
    if [[ -z $next ]]; then
      if [[ ! -s $work/targets ]]; then printf "$ITO_GITLAB_REPORTS_NO_VISIBLE_PROJECTS_FOR_GROUP_S" "$group" >&2; fi
      break
    fi
    if [[ $next == "$cursor" ]]; then problem "$(printf "$ITO_S_REPEATED_GRAPHQL_PAGE_CURSOR" "$group")"; break; fi
    cursor=$next
    page=$((page + 1))
  done
}

graphql_known_inventory() {
  [[ -f $inventory_dir/$1 ]] && jq -ce --arg oid "$1" --argjson size "$2" '
    select(.size == $size) | . + {oid:$oid,disk:true,status:"ok"}' "$inventory_dir/$1" >> "$work/resolved"
}

# Resolve one copy per content ID, even when several branch heads share it.
graphql_cache_locks() {
  local source=$1 oid size sha bytes
  : > "$work/misses"
  : > "$work/waiting"
  : > "$work/resolved"
  jq -sr 'map(select(.status == "pending")) | unique_by(.oid)[] | [.oid,.size,.sha] | @tsv' \
    "$work/snapshots" > "$work/blobs"
  while IFS=$'\t' read -r oid size sha; do
    record_object_metric object "$oid"
    record_object_metric lock "$oid"
    if graphql_known_inventory "$oid" "$size"; then continue; fi
    if [[ $cache_enabled == true ]] && cache_read "$oid"; then
      bytes=$(wc -c < "$work/cached")
      if (( bytes == size )); then
        record_object_metric disk_hit "$oid"
        graphql_record_blob "$oid" "$size" true "$work/cached"
        continue
      fi
    fi
    if [[ $cache_enabled == true ]]; then record_object_metric disk_miss "$oid"; fi
    if (( concurrency > 1 )) && ! inventory_claim "$oid"; then
      printf '%s\t%s\t%s\n' "$oid" "$size" "$sha" >> "$work/waiting"
      continue
    fi
    printf '%s\t%s\t%s\n' "$oid" "$size" "$sha" >> "$work/misses"
  done < "$work/blobs"
  if [[ -s $work/misses ]]; then
    # Limit complexity and response size even for catalogs with many stages.
    local batches part
    batches=$(mktemp -d "$work/misses.XXXXXXXX")
    awk -F '\t' -v dir="$batches" '
      n == 4 || (n && bytes + $2 > 4194304) { close(file); n=0; bytes=0 }
      !n { file=sprintf("%s/%08d",dir,++batch) }
      { print > file; bytes += $2; n++ }
    ' "$work/misses"
    for part in "$batches"/*; do
      graphql_fetch_misses "$source" "$part"
      if [[ $retry_rest == true ]]; then break; fi
    done
    if (( concurrency > 1 )); then
      while IFS=$'\t' read -r oid size sha; do rmdir "$inventory_dir/pending-$oid"; done < "$work/misses"
    fi
    if [[ $retry_rest == true ]]; then return; fi
  fi

  # Finish every claimed batch before waiting, so projects with overlaps in
  # different orders cannot hold one another up. A failed owner publishes no
  # result; use this project's already-authorized SHA to retry independently.
  local claimed
  while IFS=$'\t' read -r oid size sha; do
    claimed=false
    if inventory_wait_claim "$oid"; then claimed=true
    elif graphql_known_inventory "$oid" "$size"; then continue; fi
    printf '%s\t%s\t%s\n' "$oid" "$size" "$sha" > "$work/retry-blob"
    graphql_fetch_misses "$source" "$work/retry-blob"
    if [[ $claimed == true ]]; then rmdir "$inventory_dir/pending-$oid"; fi
    if [[ $retry_rest == true ]]; then return; fi
  done < "$work/waiting"

  # Count a disk hit for every matching branch. For new blobs, the first
  # branch incurred the download and subsequent branches reused those bytes.
  jq -sc --slurpfile resolved "$work/resolved" '
    INDEX($resolved[]; .oid) as $blobs
    | foreach .[] as $row ({seen:{}};
        .result = ($row | if .status == "pending" then
          ($blobs[.oid] // {status:"unknown"}) as $blob
          | if $blob.status == "ok" and $blob.size != .size then .status = "unknown"
            else .status = $blob.status | .packages = ($blob.packages // {}) end
          else . end)
        | .result.hit = (.result.status == "ok" and ($blobs[$row.oid // ""].disk == true or .seen[$row.oid // ""] == true))
        | if .result.status == "ok" then .seen[$row.oid] = true else . end;
        .result)
  ' "$work/snapshots" > "$work/filled"
  while IFS=$'\t' read -r oid size; do
    record_object_metric reuse "$oid"
    cache_hit "$size"
  done < <(jq -r 'select(.hit) | [.oid,.size] | @tsv' "$work/filled")
  jq -c 'del(.hit,.size,.oid)' "$work/filled" > "$work/snapshots"
}

graphql_fetch_misses() {
  local source=$1 part=$2 oid size sha index=0 state bytes
  # Pin every content read to the commit from discovery. The blob hash also
  # catches a branch moving between GitLab's metadata resolvers.
  jq -Rn --arg path "$source" '
    [inputs | split("\t")[2]] | to_entries
    | map("lock\(.key): blobs(paths: [\"composer.lock\"], ref: \(.value | @json), first: 1) { nodes { oid rawSize rawBlob } }")
    | {variables:{path:$path},query:("query ItotadoriBlobs($path: ID!) { currentUser { id } project(fullPath: $path) { fullPath repository { " + join(" ") + " } } }")}
  ' < "$part" > "$work/request"
  local count halves
  count=$(wc -l < "$part")
  cache_downloads=$((cache_downloads + count))
  if [[ $active_api == rest && -n $view ]]; then
    retry_rest=true
  else
    graphql_request
    if (( count > 1 )) && graphql_over_limit; then
      halves=$(mktemp -d "$work/payload.XXXXXXXX")
      awk -v half="$((count / 2))" -v dir="$halves" '{ print > (dir (NR <= half ? "/left" : "/right")) }' "$part"
      graphql_fetch_misses "$source" "$halves/left"
      if [[ $retry_rest != true ]]; then graphql_fetch_misses "$source" "$halves/right"; fi
      return 0
    fi
    if [[ $api_mode == auto && ( $gql_state == unsupported || $gql_state == retry ) ]]; then
      graphql_failure "$source"
    fi
  fi
  if [[ $retry_rest == true ]]; then
    if [[ -z $view ]]; then return; fi
    # Keep successful batches; only unresolved immutable commits need REST.
    jq -Rnc 'inputs | split("\t")[0] | {oid:.,status:"retry_rest"}' < "$part" >> "$work/resolved"
    retry_rest=false
    return 0
  fi
  if [[ $gql_state != ok && $gql_state != partial ]]; then
    problem "$source: $gql_reason."
  else
    while IFS=$'\t' read -r oid size sha; do
      state=unknown
      if jq -ej --arg source "$source" --arg alias "lock$index" --arg oid "$oid" --argjson size "$size" '
          select(.data.project.fullPath == $source and (any(.errors[]?; .path[2] == $alias) | not))
          | .data.project.repository[$alias].nodes | select(length == 1) | .[0]
          | select(.oid == $oid and (.rawSize | tonumber) == $size) | .rawBlob | select(type == "string")
        ' "$work/body" > "$work/cached" 2>/dev/null; then
        bytes=$(wc -c < "$work/cached")
        if (( bytes != size )); then
          state=truncated
          printf '0 G %s\n' "$transfer_id" >> "$lane_file"
        elif cache_verify "$oid" "$work/cached"; then state=ok; fi
      fi
      if [[ $state == ok ]]; then record_object_metric downloaded "$oid"; graphql_record_blob "$oid" "$size" false "$work/cached"
      else jq -cn --arg oid "$oid" --arg status "$state" '{oid:$oid,status:$status}' >> "$work/resolved"; fi
      index=$((index + 1))
    done < "$part"
  fi
}

graphql_record_blob() {
  local oid=$1 size=$2 disk=$3 path=$4 status=ok
  if ! lock_rows "$path" ""; then status=invalid; : > "$work/lock-rows"
  else
    inventory_store "$oid" "$size"
    if [[ $disk == false && $cache_enabled == true ]]; then
      cache_write "$oid" "$path" || printf "$ITO_COULD_NOT_CACHE_LOCKFILE" >&2
    fi
  fi
  jq -cs --arg oid "$oid" --arg status "$status" --argjson size "$size" --argjson disk "$disk" \
    '{oid:$oid,status:$status,size:$size,disk:$disk,packages:INDEX(.[] | del(.source); .package)}' \
    "$work/lock-rows" >> "$work/resolved"
}

# Only the profiling path (or a large single-SHA lock) extracts inline blobs.
# Hash actual downloaded bytes. A commit SHA is not a content identifier.
graphql_inline_rows() {
  local response=$1 source=$2 alias sha size status
  jq -r 'select(.status=="raw") | [.alias, (.sha // "-"), .size] | @tsv' "$work/snapshots" > "$work/raw-aliases"
  [[ -s $work/raw-aliases ]] || return 0
  : > "$work/parsed-inline"
  while IFS=$'\t' read -r alias sha size; do
    status=ok
    if ! jq -ej --arg alias "$alias" '.data.project.repository[$alias].nodes[0].rawBlob' "$response" > "$work/raw-lock" ||
       ! downloaded_lock_rows "$work/raw-lock" "$source" "$sha" '' "$size"; then
      status=invalid
      : > "$work/lock-rows"
    fi
    jq -cs --arg alias "$alias" --arg status "$status" '{alias:$alias,status:$status,packages:INDEX(.[] | del(.source);.package)}' \
      "$work/lock-rows" >> "$work/parsed-inline"
  done < "$work/raw-aliases"
  jq -nc --slurpfile result "$work/parsed-inline" --slurpfile snapshots "$work/snapshots" '
    INDEX($result[];.alias) as $index | $snapshots[] |
    if .status=="raw" then (. + $index[.alias] | del(.alias,.size)) else . end' > "$work/filled"
  mv "$work/filled" "$work/snapshots"
}

graphql_project() {
  local path=$1 jobs=$2 source branch status optional count offset page_file="$work/bundle" query_prod=$verify_prod need_heads=$doctor_detail pinned=false job_fields=''
  if [[ -n $view ]]; then
    need_heads=true
    pinned=true
    if [[ -s $work/view-stages && ! -f ${scan_work:-$work}/no-job-fields ]] && jq -e 'length > 0' "$work/view-stages" >/dev/null; then
      job_fields="jobs(first: 100) { $history_job_fields }"
    fi
  fi
  if [[ $action == doctor ]]; then bundle_result="$ITO_UNSUCCESSFUL"; fi
  local gql_bundled_jobs=false
  if [[ -f ${scan_work:-$work}/no-blob-oid ]]; then graphql_cache=false; fi
  while :; do
    if [[ -n $job_fields ]]; then gql_bundled_jobs=true; else gql_bundled_jobs=false; fi
    if [[ $pinned == false && $cache_enabled == true && $graphql_cache == false ]]; then
      count=$(jq -L "$root/lib" 'include "branches"; requested_branches | length' "$work/columns")
      cache_downloads=$((cache_downloads + count))
    fi
    jq -n -L "$root/lib" --arg path "$path" --slurpfile columns "$work/columns" \
      --argjson pinned "$pinned" --arg job_fields "$job_fields" --argjson tree_search "$tree_search" --argjson detail "$need_heads" --argjson cache "$graphql_cache" \
      --argjson verify "$query_prod" --argjson jobs "$jobs" --arg environment "${prod_environment:-}" \
      -f "$root/lib/graphql-project.jq" > "$work/request"
    graphql_request
    # Preserve the branch evidence on instances without this job schema.
    if [[ -n $job_fields && ( ( $http_status == 200 && $gql_state == unsupported ) || $gql_state == retry ) ]]; then
      job_fields=''
      if graphql_missing_field 'jobs|refName|createdByTag'; then
        : > "${scan_work:-$work}/no-job-fields"
      fi
      continue
    fi
    # In strict mode a missing CI field must not cost us the repository data.
    if [[ $graphql_cache == true ]] && graphql_missing_field oid; then
      graphql_cache=false
      : > "${scan_work:-$work}/no-blob-oid"
      printf "$ITO_GRAPHQL_BLOB_FALLBACK" "$path" >&2
    elif [[ $query_prod == true && $api_mode == graphql && $http_status == 200 && $gql_state == unsupported ]]; then
      problem "$(printf "$ITO_GRAPHQL_PROD_UNAVAILABLE" "$path")"
      query_prod=false
    else
      break
    fi
  done
  if [[ $gql_state != ok && $gql_state != partial ]]; then
    graphql_failure "$path"
    return
  fi
  if ! jq -e '.data.project | (.fullPath | type == "string" and length > 0)
      and (.repository | type == "object")' "$work/body" >/dev/null 2>&1; then
    problem "$(printf "$ITO_S_GITLAB_PROJECT_NOT_FOUND_OR_ACCESS_DENIED" "$path")"
    return
  fi
  if [[ $pinned == true ]]; then
    if ! jq -e --arg p "$path" '.data.project.fullPath == $p' "$work/body" >/dev/null; then
      problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$path")"; return
    fi
    if [[ -z $view_id ]]; then
      view_id=$(jq -r -L "$root/lib" 'include "evidence"; .data.project.id | git_id // empty' "$work/body")
    fi
    if [[ -n $job_fields ]]; then
      jq -c '{data:{project:{jobs:.data.project.jobs}},errors:[.errors[]? | select(.path[0:2] == ["project","jobs"])]}' "$work/body" > "$work/initial-jobs"
    fi
  fi
  source=$(jq -r '.data.project.fullPath' "$work/body")
  if jq -e '.data.project.repository.empty == true' "$work/body" >/dev/null; then
    record_empty_project "$source" "$jobs"
    return
  fi
  local bundle_attempt=$transfer_id
  mv "$work/body" "$work/bundle"
  if ! count=$(jq -er '.data.project.repository.branchCount | select(type == "number" and . > 0 and . == floor)' "$work/bundle"); then
    problem "$(printf "$ITO_S_INVALID_BRANCH_COUNT" "$source")"
    return
  fi
  : > "$work/names"
  offset=0
  while (( offset < count )); do
    if (( offset > 0 )); then
      jq -n --arg path "$source" --argjson offset "$offset" '{
        query: "query ItotadoriBranches($path: ID!, $offset: Int!) { currentUser { id } project(fullPath: $path) { repository { branchNames(searchPattern: \"*\", offset: $offset, limit: 100) } } }",
        variables: {path: $path, offset: $offset}
      }' > "$work/request"
      graphql_request
      if [[ $gql_state != ok ]]; then graphql_failure "$source"; return; fi
    fi
    if ! jq -ec '.data.project.repository.branchNames
        | select(type == "array" and length > 0 and all(.[]; type == "string" and length > 0)) | .[]' \
        "$page_file" >> "$work/names" 2>/dev/null; then
      problem "$(printf "$ITO_S_INCOMPLETE_GRAPHQL_BRANCH_LIST" "$source")"
      return
    fi
    offset=$(wc -l < "$work/names")
    page_file="$work/body"
  done
  if ! jq -se --argjson count "$count" '(unique | length) == $count and length == $count' "$work/names" >/dev/null; then
    problem "$(printf "$ITO_S_INCONSISTENT_GRAPHQL_BRANCH_LIST" "$source")"
    return
  fi
  branches_checked=true
  if [[ $tree_search == true ]]; then find_graphql_project "$source"; return; fi
  if [[ $pinned == true ]]; then
    jq -c -L "$root/lib" --slurpfile columns "$work/columns" --slurpfile names "$work/names" \
      -f "$root/lib/view-heads.jq" "$work/bundle" > "$work/snapshots" || { problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$source")"; return; }
    while IFS=$'\t' read -r branch status optional; do
      if [[ $status == missing_branch && $optional != true ]]; then problem "$(printf "$ITO_S_BRANCH_S_IS_MISSING" "$source" "$branch")"
      elif [[ $status == unknown ]]; then problem "$(printf "$ITO_S_INVALID_JOB_DATA" "$source")"; fi
    done < <(jq -r '[.branch,.status,.optional] | @tsv' "$work/snapshots")
    record_project "$source" "" "$jobs"
    return
  fi
  if ! jq -c -L "$root/lib" --argjson packages "$packages" --slurpfile columns "$work/columns" \
      --argjson cache "$graphql_cache" --argjson profile "$profile" --slurpfile names "$work/names" -f "$root/lib/graphql-locks.jq" "$work/bundle" > "$work/snapshots"; then
    problem "$(printf "$ITO_S_INVALID_GRAPHQL_LOCKFILE_DATA" "$source")"
    return
  fi
  if [[ $graphql_cache == true ]]; then
    graphql_cache_locks "$source"
    if [[ $retry_rest == true ]]; then return; fi
  elif [[ $profile == true ]]; then
    graphql_inline_rows "$work/bundle" "$source"
  fi
  if jq -se 'any(.[]; .status == "truncated")' "$work/snapshots" >/dev/null; then
    gql_state=retry
    gql_reason="$ITO_INCOMPLETE_FILE_CONTENT_FROM_GRAPHQL"
    if [[ $graphql_cache != true ]]; then printf '0 G %s\n' "$bundle_attempt" >> "$lane_file"; fi
    graphql_errors=$((graphql_errors + 1))
    if [[ $api_mode == auto ]]; then graphql_failure "$source"; return; fi
  fi
  if [[ $doctor_detail == true ]] && ! jq -se -L "$root/lib" 'include "evidence";
       all(.[]; .status == "missing_branch" or .status == "unknown" or (.sha | sha))' \
       "$work/snapshots" >/dev/null; then
    problem "$(printf "$ITO_MISSING_BRANCH_COMMIT_IDS" "$source")"
  fi
  jq -r '[.branch,.status,.optional] | @tsv' "$work/snapshots" > "$work/plan"
  while IFS=$'\t' read -r branch status optional; do
    case $status in
      ok) lockfiles_read=$((lockfiles_read + 1)) ;;
      missing_branch) if [[ $optional != true ]]; then problem "$(printf "$ITO_S_BRANCH_S_IS_MISSING" "$source" "$branch")"; fi ;;
      missing_lock) printf "$ITO_S_S_NO_COMPOSER_LOCK_AT_REPOSITORY_ROOT" "$source" "$branch" >&2 ;;
      invalid) problem "$(printf "$ITO_S_S_INVALID_JSON_OR_COMPOSER_LOCKFILE_STRUCTURE" "$source" "$branch")" ;;
      *) problem "$(printf "$ITO_S_S_GRAPHQL_COULD_NOT_READ_THE_COMPLETE_LOCKFILE" "$source" "$branch")" ;;
    esac
  done < "$work/plan"
  if [[ $action == doctor && $incomplete == 0 && $lockfiles_read -gt 0 ]]; then bundle_result=OK; fi
  record_project "$source" "" "$jobs" "$query_prod"
}

doctor_access() {
  local rest_ok=false graphql_ok=false
  bundle_result="$ITO_NOT_CHECKED"
  if [[ $api_mode != graphql ]]; then
    if ! api_request rest "$api/user"; then
      printf "$ITO_REST_AUTH_NETWORK_ERROR" "$curl_status"
    elif [[ $http_status == 200 ]] &&
        jq -e '.id | type == "number"' "$work/body" >/dev/null 2>&1; then
      rest_ok=true
      printf "$ITO_REST_API_AND_AUTHENTICATION_OK"
    else
      printf "$ITO_REST_API_AND_AUTHENTICATION_ERROR_HTTP_S" "$http_status"
    fi
  fi
  if [[ $api_mode != rest ]]; then
    printf '%s\n' '{"query":"query ItotadoriAccess { currentUser { id } }"}' > "$work/request"
    graphql_request
    if [[ $gql_state == ok ]]; then
      graphql_ok=true
      printf "$ITO_GRAPHQL_AND_AUTHENTICATION_OK"
    else
      printf "$ITO_GRAPHQL_AND_AUTHENTICATION_S" "$gql_reason"
    fi
  fi
  if [[ $graphql_ok == false ]]; then
    if [[ $rest_ok == false ]]; then problem "$ITO_COULD_NOT_AUTHENTICATE_TO_AN_API"; exit 1; fi
    active_api=rest
  fi
}

doctor_result() {
  local branch_result="$ITO_NOT_CHECKED" lock_result="$ITO_NOT_CHECKED"
  if [[ $branches_checked == true ]]; then branch_result=OK; fi
  if [[ -n $projects || -n $group ]]; then
    if (( lockfiles_read == 0 )); then
      lock_result="$ITO_NO_READABLE_COMPOSER_LOCK"
      problem "$ITO_COULD_NOT_EVALUATE_COMPOSER_LOCK_IN_THE_TEST_PROJECT"
    elif [[ $doctor_locks_ok == false ]]; then
      lock_result="$ITO_INCOMPLETE"
    else
      lock_result=OK
    fi
  fi
  printf "$ITO_BRANCH_QUERY_S_LOCKFILE_QUERY_S_BATCHED_QUERY_S" \
    "$branch_result" "$lock_result" "$bundle_result"
  if [[ -s $work/data ]]; then
    jq -r -L "$root/lib" --arg origin "${gitlab_url%/}" --argjson detail "$doctor_detail" \
      --argjson verify "$verify_prod" --arg environment "${prod_environment:-}" \
      --arg branch "${prod_branch:-}" --arg history_state "$history_state" --slurpfile history "$work/history" \
      --slurpfile columns "$work/columns" -f "$root/lib/doctor.jq" "$work/data"
  fi
  if (( incomplete )); then
    printf "$ITO_API_RECOMMENDATION_VERIFICATION_INCOMPLETE"
  elif [[ -z $projects && -z $group ]]; then
    printf "$ITO_SET_GITLAB_GROUP_OR_GITLAB_PROJECTS_TO_TEST_A_PROJECT"
  elif [[ $bundle_result == OK && $fallbacks -gt 0 ]]; then
    printf "$ITO_RECOMMENDED_API_MODE_AUTO_REST_FOR_HISTORY"
  elif [[ $bundle_result == OK ]]; then
    printf "$ITO_RECOMMENDED_API_MODE_GRAPHQL"
  else
    printf "$ITO_RECOMMENDED_API_MODE_REST"
  fi
}
