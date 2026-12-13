#!/usr/bin/env bash

cache_location() {
  local base
  read_setting base ITOTADORI_CACHE_DIR ''
  base=${base:-${XDG_CACHE_HOME:-${HOME:?}/.cache}/itotadori}
  [[ $base == /* && $base != *[[:cntrl:]]* ]] || die "$ITO_ITOTADORI_CACHE_DIR_REQUIRES_AN_ABSOLUTE_PATH"
  printf '%s/blobs-v1\n' "${base%/}"
}

cache_setup() {
  read_setting http_compression ITOTADORI_HTTP_COMPRESSION true
  read_setting cache_enabled ITOTADORI_CACHE false
  case $1 in --cache) cache_enabled=true ;; --no-cache) cache_enabled=false ;; esac
  case $http_compression in true|false) ;; *) die "$ITO_ITOTADORI_HTTP_COMPRESSION_MUST_BE_TRUE_OR_FALSE" ;; esac
  case $cache_enabled in true|false) ;; *) die "$ITO_ITOTADORI_CACHE_MUST_BE_TRUE_OR_FALSE" ;; esac
  graphql_cache=$cache_enabled
  rest_metadata=$cache_enabled
  if [[ $tree_search == true ]]; then return 0; fi
  # A verified inventory belongs to this invocation and package selection only.
  # Workers share it after fresh, authorized blob metadata in their own project.
  inventory_dir=${scan_work:-$work}/inventories
  mkdir -p -- "$inventory_dir"
  cache_hash_tool=''
  if [[ $cache_enabled == false ]]; then
    if command -v shasum >/dev/null || { command -v sha1sum >/dev/null && command -v sha256sum >/dev/null; }; then
      select_blob_hash
    fi
    return 0
  fi
  cache_dir=$(cache_location)
  mkdir -p -- "$cache_dir" && cache_private && chmod 700 "$cache_dir" ||
    die "$(printf "$ITO_CANNOT_OPEN_PRIVATE_CACHE_DIRECTORY_S" "$cache_dir")"
  select_blob_hash
}

select_blob_hash() {
  if command -v sha1sum >/dev/null && command -v sha256sum >/dev/null; then cache_hash_tool=coreutils
  elif command -v shasum >/dev/null; then cache_hash_tool=shasum
  else die "$ITO_HASH_TOOLS_REQUIRED"; fi
}

cache_private() {
  [[ -d $cache_dir && -O $cache_dir && ! -L $cache_dir ]]
}

valid_oid() {
  [[ $1 =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]
}

cache_manage() {
  local entry name oid size count=0 bytes=0
  if [[ -e $cache_dir || -L $cache_dir ]]; then
    cache_private || die "$(printf "$ITO_CACHE_DIRECTORY_IS_NOT_OWNED_BY_THIS_USER_S" "$cache_dir")"
    for entry in "$cache_dir"/blob-*.lock; do
      [[ -f $entry && ! -L $entry ]] || continue
      name=${entry##*/blob-}
      oid=${name%.lock}
      valid_oid "$oid" || continue
      if [[ $1 == clear ]]; then
        rm -f -- "$entry"
      else
        size=$(wc -c < "$entry") || die "$ITO_CANNOT_READ_CACHE_ENTRY"
        bytes=$((bytes + size))
      fi
      count=$((count + 1))
    done
  fi
  if [[ $1 == clear ]]; then printf "$ITO_S_LOCKFILES_REMOVED_D" "$cache_dir" "$count"
  else printf "$ITO_S_LOCKFILES_D_CONTENT_D_B" "$cache_dir" "$count" "$bytes"; fi
}

git_blob_digest() {
  local path=$1 bits=$2 size=$3 digest
  local -a hash
  if [[ $cache_hash_tool == shasum ]]; then hash=(shasum -b -a "$bits")
  else hash=("sha${bits}sum"); fi
  digest=$({ printf 'blob %d\0' "$size" && cat "$path"; } | "${hash[@]}") || return 1
  printf '%s\n' "${digest%% *}"
}

cache_verify() {
  local oid=$1 path=$2 bits=1 size digest
  valid_oid "$oid" || return 1
  if (( ${#oid} == 64 )); then bits=256; fi
  size=$(wc -c < "$path") && digest=$(git_blob_digest "$path" "$bits" "$size") || return 1
  [[ $digest == "$oid" ]]
}

cache_read() {
  local entry="$cache_dir/blob-$1.lock"
  [[ -f $entry && ! -L $entry ]] || return 1
  if cp "$entry" "$work/cached" && cache_verify "$1" "$work/cached"; then return 0; fi
  printf "$ITO_CORRUPT_CACHE_ENTRY" >&2
  return 1
}

# Publish only complete, validated blobs. Readers see either the old or the new file.
cache_write() (
  local entry="$cache_dir/blob-$1.lock" tmp_blob
  [[ ! -d $entry ]] || return 1
  tmp_blob=$(mktemp "$cache_dir/.write.XXXXXXXX") || return 1
  trap 'rm -f -- "$tmp_blob"' EXIT
  cat "$2" > "$tmp_blob" && mv -f -- "$tmp_blob" "$entry"
)

cache_hit() {
  cache_hits=$((cache_hits + 1))
  cache_bytes=$((cache_bytes + $1))
}


# Never call these with an untrusted key. Only verified bytes produce an inventory.
inventory_store() {
  local oid=$1 size=$2 tmp_inventory
  tmp_inventory=$(mktemp "$inventory_dir/.inventory.XXXXXXXX") || return 1
  jq -cs --argjson size "$size" '{size:$size,packages:INDEX(.[] | del(.source); .package)}' \
    "$work/lock-rows" > "$tmp_inventory" && mv -f -- "$tmp_inventory" "$inventory_dir/$oid"
}

# In-flight coordination is per scan, never persistent. Only a worker whose
# own project authorized this OID may wait for or reuse a verified inventory.
inventory_claim() {
  local oid=$1
  [[ ! -f $inventory_dir/$oid ]] && mkdir "$inventory_dir/pending-$oid" 2>/dev/null || return 1
  if [[ -f $inventory_dir/$oid ]]; then rmdir "$inventory_dir/pending-$oid"; return 1; fi
}

inventory_wait_claim() {
  local oid=$1 deadline=$((SECONDS + 8))
  while [[ ! -f $inventory_dir/$oid ]] && (( SECONDS < deadline )); do
    if [[ ! -d $inventory_dir/pending-$oid ]] && inventory_claim "$oid"; then return 0; fi
    sleep 0.05
  done
  return 1
}

# The caller has just received these bytes from an authorized repository.
# Re-parsing a small raw lock is cheaper than starting a portable digest tool.
# Profiling always measures its content identity when a hash tool is available.
downloaded_lock_rows() {
  local file=$1 source=$2 sha=$3 oid=$4 size=$5 bits=1
  if [[ -z $oid && -n $cache_hash_tool ]] && { [[ $profile == true ]] || (( size >= 1048576 )); }; then
    if (( ${#sha} == 64 )); then bits=256; fi
    oid=$(git_blob_digest "$file" "$bits" "$size") || return 1
  fi
  if [[ -z $oid ]]; then lock_rows "$file" "$source"; return; fi
  record_object_metric downloaded "$oid"
  record_object_metric lock "$oid"
  record_object_metric object "$oid"
  if [[ -f $inventory_dir/$oid ]]; then
    jq -c --arg src "$source" '.packages[] | . + {source:$src}' "$inventory_dir/$oid" > "$work/lock-rows" || return 1
    record_object_metric parse "$oid"
    return 0
  fi
  lock_rows "$file" "$source" && inventory_store "$oid" "$size"
}
