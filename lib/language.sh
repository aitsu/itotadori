#!/usr/bin/env bash

# Offline scans can use the language setting without parsing GitLab settings.
file_language() {
  [[ -f $root/.env && -r $root/.env ]] || return 0
  awk '
    { sub(/\r$/, ""); sub(/^[[:blank:]]+/, ""); sub(/[[:blank:]]+$/, "") }
    quote != "" { if (substr($0, length, 1) == quote) quote=""; next }
    /^[A-Za-z_][A-Za-z_0-9]*[[:blank:]]*=/ {
      key=$0; sub(/[[:blank:]]*=.*/, "", key)
      sub(/^[^=]*=[[:blank:]]*/, "")
      first=substr($0,1,1)
      if (first == "\"" || first == "\047") {
        if (length < 2 || substr($0,length,1) != first) { quote=first; next }
        $0=substr($0,2,length-2)
      }
      if (key == "ITOTADORI_LANG") language=$0
    }
    END { print language }
  ' "$root/.env"
}

select_language() {
  local choice=${ITOTADORI_LANG:-} explicit='' key value option
  cli_args=()
  while (( $# )); do
    option=$1
    shift
    case $option in
      --lang)
        [[ $# -gt 0 && -n $1 && -z $explicit ]] || die 'Usage / Aufruf: --lang en|de'
        explicit=$1
        shift ;;
      --view|--branches|--stages|--text|--file|--group|--gitlab-url|--project|--format|--package|--constraint|--name|--path|--max-file-bytes|--max-total-bytes|--client|--priority|--developer)
        cli_args+=("$option")
        if (( $# )); then cli_args+=("$1"); shift; fi ;;
      *) cli_args+=("$option") ;;
    esac
  done
  if [[ -n $explicit ]]; then choice=$explicit
  elif [[ -z $choice ]]; then choice=$(file_language); fi
  if [[ -z $choice ]]; then
    case ${LC_ALL:-${LC_MESSAGES:-${LANG:-}}} in de|de[_@.-]*) choice=de ;; *) choice=en ;; esac
  fi
  case $choice in en|de) ;; *) die 'Supported languages / Unterstützte Sprachen: en, de' ;; esac
  command -v jq >/dev/null || die 'jq required / jq fehlt.'
  # NUL delimiters preserve newlines and quotes. Only our own variables are exported.
  while IFS= read -r -d '' key && IFS= read -r -d '' value; do
    export "ITO_$key=$value"
  done < <(jq -jr 'to_entries[] | (.key|ascii_upcase), "\u0000", .value, "\u0000"' "$root/lib/locales/$choice.json")
  [[ -n ${ITO_HELP:-} ]] || die 'Language catalog unavailable / Sprachkatalog fehlt.'
}
