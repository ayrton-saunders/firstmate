#!/usr/bin/env bash
# Human-owned primary activation after an update. Never stops a session.
# Usage: fm-relaunch-primary.sh <home> <harness>
# Invoke the copy in the intended Git checkout. <home> is required; relative
# paths resolve from the caller's directory.
set -eu

refuse() { printf 'fm-relaunch-primary: %s\n' "$*" >&2; exit 1; }

if [ "${1:-}" = --help ] && [ "$#" -eq 1 ]; then
  printf '%s\n' 'Usage: fm-relaunch-primary.sh <home> <harness>' \
    'Run the copy in the intended checkout after quitting the old primary.' \
    'Harnesses: claude, codex, opencode, pi, pi-signed, grok, cursor, omp, agy.'
  exit 0
fi
[ "$EUID" -ne 0 ] || refuse 'do not launch a primary as root'
[ "$#" -eq 2 ] && [ -n "$1" ] || refuse 'expected <home> <harness>; see --help'
harness=$2
case "$harness" in
  claude|codex|opencode|pi|pi-signed|grok|cursor|omp|agy) ;;
  *) refuse 'select a supported primary harness; see --help' ;;
esac

# Keep user preferences and credentials, not inherited path or session identity.
unset CDPATH FM_ROOT_OVERRIDE FM_ROOT FM_STATE_OVERRIDE FM_DATA_OVERRIDE \
  FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE FM_TASK_ID FM_TASK_INBOX \
  FM_SUPERVISION_ACTOR FM_SUPERVISION_PRIMARY_HARNESS FM_SESSIONSTART_SUPERVISOR_PID \
  FM_BRANCH_REPORT_TURN FM_WATCH_PREDECESSOR_ARM_PID COMPACT_ADVISER_DISABLE \
  GOTMPDIR TRACEPARENT LAVISH_AXI_HOST FM_PI_HARNESS FM_OMP_HARNESS FM_HERMES_HARNESS \
  CLAUDECODE CLAUDE_PID CLAUDE_CODE_SESSION_ID PI_CODING_AGENT GROK_AGENT CURSOR_AGENT CURSOR_INVOKED_AS \
  GEMINI_CLI ATLASSIAN_AGENT_TYPE ROVODEV_CLI

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd -P -- "$SCRIPT_DIR/.." && pwd -P)
home=$(cd -P -- "$1" && pwd -P) || refuse "cannot open home: $1"
export FM_HOME="$home"

# The caller's Git environment must not select a different repository or HEAD.
git_vars=$(git rev-parse --local-env-vars) || refuse 'cannot determine Git environment overrides'
while IFS= read -r var; do
  case "$var" in GIT_CONFIG|GIT_CONFIG_COUNT|GIT_CONFIG_PARAMETERS) continue ;; esac
  unset "$var"
done <<< "$git_vars"
unset GIT_NAMESPACE

strip_worker_hooks() {
  local count=${GIT_CONFIG_COUNT:-0} i kept=0 key value
  case "$count" in *[!0-9]*) refuse 'invalid GIT_CONFIG_COUNT' ;; esac
  count=${count#"${count%%[!0]*}"}
  count=${count:-0}
  [ "${#count}" -le 10 ] && [ "$count" -le 2147483647 ] || refuse 'invalid GIT_CONFIG_COUNT'
  for ((i=0; i<count; i++)); do
    key=GIT_CONFIG_KEY_$i value=GIT_CONFIG_VALUE_$i
    [ "${!key+x}${!value+x}" = xx ] || refuse 'incomplete GIT_CONFIG_COUNT entries'
    if [ "${!key}" = core.hooksPath ]; then
      case "${!value}" in /*/?*.git-hooks) continue ;; esac
    fi
    if [ "$kept" -ne "$i" ]; then
      export "GIT_CONFIG_KEY_$kept=${!key}" "GIT_CONFIG_VALUE_$kept=${!value}"
    fi
    kept=$((kept + 1))
  done
  if [ "$kept" -ne "$count" ]; then
    for ((i=kept; i<count; i++)); do unset "GIT_CONFIG_KEY_$i" "GIT_CONFIG_VALUE_$i"; done
    export GIT_CONFIG_COUNT=$kept
  fi
}
strip_worker_hooks
cd -- "$root"
prefix=$(git rev-parse --show-prefix) || refuse "not in a Git checkout: $root"
[ -z "$prefix" ] || refuse "not at a Git checkout root: $root"
revision=$(git rev-parse --verify HEAD) || refuse "cannot resolve source HEAD in $root"

state="$home/state"
if [ -e "$state" ] || [ -L "$state" ]; then
  [ -d "$state" ] && [ -x "$state" ] || refuse "cannot inspect session lock in $state"
fi
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"
lock="$state/.lock"
if [ -e "$lock" ] || [ -L "$lock" ]; then
  [ -f "$lock" ] && [ ! -L "$lock" ] || refuse "cannot verify session lock: $lock"
  lock_pid=$(cat "$lock" 2>/dev/null) || refuse "cannot read session lock: $lock"
  if fm_session_lock_pid_blocks_reclaim "$lock_pid"; then
    refuse "primary still holds the session lock (PID $lock_pid); quit it normally first"
  fi
fi

bin=$harness
args=()
case "$harness" in
  cursor) bin=cursor-agent; args=(--trust) ;;
  grok) args=(--trust) ;;
  pi-signed) export FM_PI_HARNESS=pi-signed ;;
  omp) export FM_OMP_HARNESS=omp ;;
esac
executable=$(type -P "$bin") || refuse "primary harness not found on PATH: $bin"
if [ "$harness" = opencode ]; then
  version=$("$executable" --version) || refuse 'cannot determine OpenCode version'
  case "$version" in
    1.*) ;;
    [2-9].*|[1-9][0-9]*.*) args=(--standalone) ;;
    *) refuse 'unrecognized OpenCode version' ;;
  esac
fi

printf 'source HEAD: %s\nsource: %s\nhome: %s\nharness: %s\n' "$revision" "$root" "$home" "$harness"
exec "$executable" ${args[@]+"${args[@]}"}
