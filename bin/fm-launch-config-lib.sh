# shellcheck shell=bash

fm_read_launch_setting() {
  local file=$1 setting=${1##*/} present
  present=${2:-}
  if [ -z "$present" ]; then
    present=$(fm_config_source_present "$file") || return 1
  fi
  if [ "$present" = 0 ]; then
    case "$setting" in claude-permission-mode|codex-approval-mode) printf 'bypass\n' ;; esac
    return 0
  fi
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    printf 'error: config/%s must be a readable regular file\n' "$setting" >&2
    return 1
  fi
  local value
  case "$setting" in
    launch-env-allowlist)
      jq -Rrs 'split("\n") | map(select(. != "" and (startswith("#") | not))) |
        if all(.[]; test("^[A-Za-z_][A-Za-z0-9_]*$")) then .[]
        else error("expected environment names only") end' "$file" 2>/dev/null && return 0
      ;;
    claude-permission-mode)
      value=$(tr -d '[:space:]' <"$file") || return 1
      case "$value" in bypass|auto) printf '%s\n' "$value"; return 0 ;; esac
      ;;
    codex-approval-mode)
      value=$(perl -0777 -pe 's/\A\s+|\s+\z//g' <"$file") || return 1
      case "$value" in bypass|approve-for-me) printf '%s\n' "$value"; return 0 ;; esac
      ;;
    lavish-axi-host)
      value=$(cat "$file") || return 1
      case "$value" in ''|*[[:space:][:cntrl:]]*) ;; *) printf '%s\n' "$value"; return 0 ;; esac
      ;;
  esac
  case "$setting" in
    launch-env-allowlist) echo 'error: config/launch-env-allowlist must contain one environment name per line, blank lines, or # comments' >&2 ;;
    claude-permission-mode) echo "error: config/claude-permission-mode holds '$value'; accepted values are: bypass (--dangerously-skip-permissions, the default when the file is absent), auto (--permission-mode auto)" >&2 ;;
    codex-approval-mode) echo "error: config/codex-approval-mode holds '$value'; accepted values are: bypass (the default), approve-for-me" >&2 ;;
    lavish-axi-host) echo 'error: config/lavish-axi-host must contain one non-empty address without whitespace' >&2 ;;
  esac
  return 1
}
