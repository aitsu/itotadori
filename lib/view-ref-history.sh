#!/usr/bin/env bash
# Read all build attempts, including retries, for a pipeline or a ref.
ref_history_page() {
  jq -n -L "$root/lib" --arg p "$1" --arg ref "$2" --arg src "$3" --arg iid "$4" --arg cursor "$5" \
    'include "ref-history"; history_request($p;$ref;$src;$iid;$cursor)' > "$work/request" || return 1
  graphql_request
  if [[ $gql_state != ok ]]; then
    if graphql_missing_field 'metadata|pipelines|refName|createdByTag'; then
      : > "${scan_work:-$work}/no-ref-history"
    fi
    return 1
  fi
  # GitLab 17 added explicit child pipeline listings. An older instance
  # returning an empty list cannot establish that all children were read.
  if [[ -z $4 ]] && jq -e '.data.metadata.version | strings | split(".")[0] | tonumber? < 17' "$work/body" >/dev/null; then
    : > "${scan_work:-$work}/no-ref-history"
    return 1
  fi
  jq -ce -L "$root/lib" --arg p "$1" --arg ref "$2" --arg iid "$4" \
    'include "ref-history"; history_page($p;$ref;$iid)' "$work/body" > "$work/ref-page" 2>/dev/null || return 1
  jq -c -L "$root/lib" --argjson graphql true --slurpfile targets "$work/view-stages" \
    -f "$root/lib/view-jobs.jq" "$work/ref-page" >> "$work/ref-jobs"
}

# A late manual deployment can belong to any pipeline on this ref. Enumerate
# regular and child pipelines, without a time cutoff or a pipeline status filter.
view_ref_history() {
  local project=$1 ref source cursor iid inner
  : > "$work/ref-jobs"
  while IFS= read -r ref; do
    for source in '' parent_pipeline; do
      cursor=''
      : > "$work/ref-cursors"
      while :; do
        ref_history_page "$project" "$ref" "$source" '' "$cursor" || return 1
        cursor=$(jq -r '.next' "$work/ref-page")
        jq -r '.overflow[] | @tsv' "$work/ref-page" > "$work/ref-overflow"
        while IFS=$'\t' read -r iid inner; do
          : > "$work/pipeline-cursors"
          while [[ -n $inner ]]; do
            if grep -Fxq -- "$inner" "$work/pipeline-cursors"; then return 1; fi
            printf '%s\n' "$inner" >> "$work/pipeline-cursors"
            ref_history_page "$project" "$ref" "$source" "$iid" "$inner" || return 1
            inner=$(jq -r '.overflow[0][1] // ""' "$work/ref-page")
          done
        done < "$work/ref-overflow"
        [[ -n $cursor ]] || break
        if grep -Fxq -- "$cursor" "$work/ref-cursors"; then return 1; fi
        printf '%s\n' "$cursor" >> "$work/ref-cursors"
      done
    done
  done < <(jq -r 'map(.source_branch) | unique[]' "$work/view-stages")
  # Accept only positive pipeline evidence for each requested stage; use
  # project jobs to resolve empty/permission-filtered listings and any gaps.
  jq -en --slurpfile targets "$work/view-stages" --slurpfile known "$work/view-jobs" --slurpfile found "$work/ref-jobs" '
    ($found | INDEX(.[]; [.stage,.id]|tojson)) as $ids
    | all($known[]; $ids[([.stage,.id]|tojson)] != null)
      and (($targets[0]|map(.name)) - ($found|map(.stage)) == [])' >/dev/null || return 1
  mv "$work/ref-jobs" "$work/view-jobs"
}
