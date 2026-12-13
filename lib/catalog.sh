#!/usr/bin/env bash

read_yaml_document() {
  local path=$1
  if command -v ruby >/dev/null && ruby -rpsych -rjson -e '' 2>/dev/null; then
    ruby "$root/lib/catalog.rb" "$path"
  elif command -v python3 >/dev/null && python3 -c 'import yaml' 2>/dev/null; then
    python3 "$root/lib/catalog_yaml.py" "$path"
  else
    die "$ITO_YAML_PARSER_REQUIRED"
  fi
}

read_catalog_document() {
  local path=$1
  [[ -f $path && -r $path ]] || die "$(printf "$ITO_CATALOG_MISSING_OR_UNREADABLE_FILE_S" "$path")"
  case $path in
    *.json)
      jq -cn --stream --arg kind "${2:-}" -f "$root/lib/catalog-document.jq" < "$path" 2>/dev/null || {
        if [[ $? == 23 ]]; then die "$(printf "$ITO_DUPLICATE_STAGE_JOB" "$path")"; fi
        die "$(printf "$ITO_INVALID_JSON_CATALOG" "$path")"
      } ;;
    *)
      read_yaml_document "$path" || die "$(printf "$ITO_YAML_CATALOG_COULD_NOT_READ_S" "$path")" ;;
  esac
}

load_catalog_companion() {
  local kind=$1 override=$2 manifest_dir=$3 path
  if [[ -n $override ]]; then
    path=$override
    [[ $path == /* ]] || path=$root/$path
  else
    path=$(jq -er -L "$root/lib" --arg kind "$kind" 'include "projects";
      .files | if has($kind) then .[$kind] | project_text else "" end' "$work/manifest") ||
      die "$(printf "$ITO_CATALOG_INVALID_FILE_PATH_FOR_S" "$kind")"
    if [[ -z $path ]]; then printf '{}\n'; return; fi
    [[ $path == /* ]] || path=$manifest_dir/$path
  fi
  # Keep the effective builders path for schema diagnostics, even for a manifest fallback.
  if [[ $kind == builders ]]; then
    builders_path=${path#"$root"/}
    builders_path=${builders_path#./}
  fi
  read_catalog_document "$path" "$kind"
}

convert_yaml() (
  [[ $# -gt 0 ]] || die "$ITO_USAGE_ITOTADORI_CONVERT_YAML_FILE_YML_MORE_YAML"
  command -v jq >/dev/null || die "jq fehlt."
  umask 077
  local path dir dest stage previous i
  local -a staged=() destinations=()
  trap 'for stage in ${staged[@]+"${staged[@]}"}; do rm -f -- "$stage"; done' EXIT
  trap 'exit 1' HUP INT TERM
  for path in "$@"; do
    case $path in *.yml|*.yaml) ;; *) die "$(printf "$ITO_SPECIFY_A_YML_OR_YAML_FILE_S" "$path")" ;; esac
    [[ -f $path && -r $path ]] || die "$(printf "$ITO_MISSING_OR_UNREADABLE_YAML_FILE_S" "$path")"
    dir=$(CDPATH='' cd -P -- "$(dirname -- "$path")" && pwd -P) || die "$(printf "$ITO_CANNOT_READ_DIRECTORY_S" "$path")"
    path=$dir/${path##*/}
    dest=${path%.*}.json
    [[ ! -e $dest && ! -L $dest ]] || die "$(printf "$ITO_DESTINATION_ALREADY_EXISTS_S" "$dest")"
    for previous in ${destinations[@]+"${destinations[@]}"}; do
      [[ $previous != "$dest" ]] || die "$(printf "$ITO_DESTINATION_SELECTED_MORE_THAN_ONCE_S" "$dest")"
    done
    stage=$(mktemp "${dest%/*}/.itotadori-convert.XXXXXXXX") || die "$ITO_CANNOT_CREATE_TEMPORARY_FILE"
    staged+=("$stage")
    destinations+=("$dest")
    read_yaml_document "$path" | jq -e -L "$root/lib" '
      include "projects";
      objects | if has("files") then .files |= with_entries(.value |= (project_text | sub("\\.ya?ml$"; ".json"))) else . end
    ' > "$stage" || die "$(printf "$ITO_CONVERSION_FAILED_S" "$path")"
  done
  # Publish only complete files. A hard link also protects a concurrent writer.
  for i in "${!staged[@]}"; do
    dest=${destinations[$i]}
    [[ ! -d $dest ]] && ln "${staged[$i]}" "$dest" || die "$(printf "$ITO_CANNOT_CREATE_DESTINATION_S" "$dest")"
    printf '%s\n' "$dest"
  done
)
