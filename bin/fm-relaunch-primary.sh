#!/usr/bin/env bash
# Human-owned primary activation after an update. Never stops a session.
# Usage: fm-relaunch-primary.sh <home> <harness>
# Invoke the copy in the intended Git checkout. <home> is required; relative
# paths resolve from the caller's directory.
set -eu

refuse() { printf 'fm-relaunch-primary: %s\n' "$*" >&2; exit 1; }

[ "$EUID" -ne 0 ] || refuse 'do not launch a primary as root'
for var in FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE; do
  [ -z "${!var+x}" ] || refuse 'this shortcut supports only the standard home layout; relaunch the usual way'
done
usage='usage: fm-relaunch-primary.sh <home> <harness> (run in a fresh terminal)'
[ "$#" -eq 2 ] && [ -n "$1" ] || refuse "$usage"
harness=$2
case "$harness" in
  claude|codex|opencode|pi|pi-signed|grok|cursor|omp|agy) ;;
  *) refuse "select a supported primary harness; $usage" ;;
esac

# Keep user preferences and credentials, not inherited path or session identity.
unset CDPATH FM_ROOT_OVERRIDE FM_ROOT FM_TASK_ID FM_TASK_INBOX \
  FM_SUPERVISION_ACTOR FM_SUPERVISION_PRIMARY_HARNESS FM_SESSIONSTART_SUPERVISOR_PID \
  FM_BRANCH_REPORT_TURN FM_WATCH_PREDECESSOR_ARM_PID COMPACT_ADVISER_DISABLE \
  GOTMPDIR TRACEPARENT LAVISH_AXI_HOST FM_PI_HARNESS FM_OMP_HARNESS FM_HERMES_HARNESS \
  CLAUDECODE CLAUDE_PID CLAUDE_CODE_SESSION_ID PI_CODING_AGENT GROK_AGENT CURSOR_AGENT CURSOR_INVOKED_AS \
  GEMINI_CLI ATLASSIAN_AGENT_TYPE ROVODEV_CLI

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd -P -- "$SCRIPT_DIR/.." && pwd -P)
home=$(cd -P -- "$1" && pwd -P) || refuse "cannot open home: $1"
export FM_HOME="$home"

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

args=()
if [ "$harness" = cursor ]; then
  executable=$(fm_cursor_resolve_binary) || exit 1
else
  executable=$(type -P "$harness") || refuse "primary harness not found on PATH: $harness"
fi
case "$harness" in
  cursor|grok) args=(--trust) ;;
  pi-signed) export FM_PI_HARNESS=pi-signed ;;
esac
if [ "$harness" = opencode ]; then
  version=$("$executable" --version) || refuse 'cannot determine OpenCode version'
  [[ "$version" =~ ([0-9]+)\.[0-9]+\.[0-9]+ ]] || refuse 'unrecognized OpenCode version'
  case "${BASH_REMATCH[1]}" in
    1) ;;
    [2-9]|[1-9][0-9]*) args=(--standalone) ;;
    *) refuse 'unrecognized OpenCode version' ;;
  esac
fi

printf 'source HEAD: %s\nsource: %s\nhome: %s\nharness: %s\n' "$revision" "$root" "$home" "$harness"
exec "$executable" ${args[@]+"${args[@]}"}
