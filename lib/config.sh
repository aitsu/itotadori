#!/usr/bin/env bash

# Keep literal assignments in memory. Indexed arrays work with macOS Bash 3.2.
file_settings=()
file_stage_mappings=''
file_gitlab_url=''

load_config() {
  local config_path=$1 line key value quote start_line n=0
  local assignment='^[[:blank:]]*(ITOTADORI_LANG|GITLAB_URL|GITLAB_TOKEN|GITLAB_GROUP|GITLAB_PROJECTS|ITOTADORI_TEAM_MEMBERS_FILE|ITOTADORI_CLIENTS_FILE|ITOTADORI_BUILDERS_FILE|ITOTADORI_PROJECT_INFO|ITOTADORI_PACKAGES|ITOTADORI_API_MODE|ITOTADORI_API_CONCURRENCY|ITOTADORI_VIEW|ITOTADORI_STAGES|ITOTADORI_BRANCH_FILTER|ITOTADORI_BRANCHES|ITOTADORI_OPTIONAL_BRANCHES|ITOTADORI_STAGE_[A-Z][A-Z0-9_]*|ITOTADORI_PROD_JOB|ITOTADORI_PROD_ENVIRONMENT|ITOTADORI_VERIFY_PROD|ITOTADORI_CACHE|ITOTADORI_CACHE_DIR|ITOTADORI_HTTP_COMPRESSION|ITOTADORI_GREP_MAX_FILE_BYTES|ITOTADORI_GREP_MAX_TOTAL_BYTES)[[:blank:]]*=(.*)$'
  [[ -e $config_path ]] || return 0
  [[ -f $config_path && -r $config_path ]] || die "$(printf "$ITO_CANNOT_READ_CONFIGURATION_S" "$config_path")"
  # Read literal values. Never execute configuration lines or echo their contents.
  while IFS= read -r line || [[ -n $line ]]; do
    n=$((n + 1))
    line=${line%$'\r'}
    [[ $line =~ ^[[:blank:]]*(#|$) ]] && continue
    [[ $line =~ $assignment ]] || die "$(printf "$ITO_INVALID_ENV_ENTRY_ON_LINE_S" "$n")"
    key=${BASH_REMATCH[1]}
    value=${BASH_REMATCH[2]}
    value=${value#"${value%%[![:blank:]]*}"}
    value=${value%"${value##*[![:blank:]]}"}
    case $value in
      \"*|\'*)
        quote=${value:0:1}
        value=${value:1}
        start_line=$n
        while [[ $value != *"$quote" ]]; do
          [[ $key == GITLAB_PROJECTS || $key == ITOTADORI_PACKAGES || $key == ITOTADORI_PROJECT_INFO ]] || die "$(printf "$ITO_UNCLOSED_QUOTE_IN_ENV_ON_LINE_S" "$start_line")"
          if ! IFS= read -r line && [[ -z $line ]]; then
            die "$(printf "$ITO_UNCLOSED_QUOTE_IN_ENV_ON_LINE_S" "$start_line")"
          fi
          n=$((n + 1))
          line=${line%$'\r'}
          # A new assignment cannot be part of a project or package name.
          [[ ! $line =~ $assignment ]] || die "$(printf "$ITO_UNCLOSED_QUOTE_IN_ENV_ON_LINE_S" "$start_line")"
          value+=$'\n'"${line%"${line##*[![:blank:]]}"}"
        done
        value=${value%"$quote"} ;;
    esac
    case $key in
      ITOTADORI_STAGE_*) file_stage_mappings+="$key=$value"$'\n' ;;
      GITLAB_URL) file_gitlab_url=$value; file_settings+=("$key=$value") ;;
      *) file_settings+=("$key=$value") ;;
    esac
  done < "$config_path"
}

# Assign to a named shell variable so even trailing newlines survive. With no
# default, a missing key returns 1; an explicitly empty value still returns 0.
read_setting() {
  local destination=$1 key=$2 index entry
  if [[ -n ${!key+x} ]]; then
    printf -v "$destination" '%s' "${!key}"
    return
  fi
  for ((index=${#file_settings[@]}-1; index>=0; index--)); do
    entry=${file_settings[index]}
    if [[ ${entry%%=*} == "$key" ]]; then
      printf -v "$destination" '%s' "${entry#*=}"
      return
    fi
  done
  [[ $# -ge 3 ]] || return 1
  printf -v "$destination" '%s' "$3"
}
