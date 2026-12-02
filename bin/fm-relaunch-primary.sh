#!/usr/bin/env bash
# Human-owned primary activation after an update. Never stops a session.
# Usage: fm-relaunch-primary.sh <home> [harness]
# Invoke the copy in the intended Git checkout. <home> is required; relative
# paths resolve from the caller's directory. An optional harness supplies the
# selection only when <home>/config/primary-harness has not been set.
set -eu

refuse() { printf 'fm-relaunch-primary: %s\n' "$*" >&2; exit 1; }

if [ "${1:-}" = --help ] && [ "$#" -eq 1 ]; then
  printf '%s\n' 'Usage: fm-relaunch-primary.sh <home> [harness]' \
    'Run the copy in the intended checkout after quitting the old primary.' \
    'Use config/primary-harness in that home, or supply the harness if unconfigured.' \
    'Harnesses: claude, codex, opencode, pi, pi-signed, grok, kimi, cursor, omp, agy.'
  exit 0
fi
uid=$(id -u) || refuse 'cannot determine effective user'
[ "$EUID" -ne 0 ] && [ "$uid" != 0 ] || refuse 'do not launch a primary as root'
[ "$#" -ge 1 ] && [ "$#" -le 2 ] && [ -n "$1" ] || refuse 'expected <home> [harness]; see --help'

# Keep user preferences and credentials, not inherited path or session identity.
unset CDPATH FM_ROOT_OVERRIDE FM_ROOT FM_STATE_OVERRIDE FM_DATA_OVERRIDE \
  FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE FM_TASK_ID FM_TASK_INBOX \
  FM_SUPERVISION_ACTOR FM_SUPERVISION_PRIMARY_HARNESS FM_SESSIONSTART_SUPERVISOR_PID \
  FM_BRANCH_REPORT_TURN FM_WATCH_PREDECESSOR_ARM_PID COMPACT_ADVISER_DISABLE \
  FM_PI_HARNESS FM_OMP_HARNESS FM_HERMES_HARNESS CLAUDECODE CLAUDE_PID \
  CLAUDE_CODE_SESSION_ID PI_CODING_AGENT GROK_AGENT CURSOR_AGENT CURSOR_INVOKED_AS \
  GEMINI_CLI ATLASSIAN_AGENT_TYPE ROVODEV_CLI

SCRIPT_DIR=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd -P -- "$SCRIPT_DIR/.." && pwd -P)
home=$(cd -P -- "$1" && pwd -P) || refuse "cannot open home: $1"
export FM_HOME="$home"

# The caller's Git environment must not select a different repository or HEAD.
git_vars=$(git rev-parse --local-env-vars) || refuse 'cannot determine Git environment overrides'
while IFS= read -r var; do unset "$var"; done <<< "$git_vars"
cd -- "$root"
prefix=$(git rev-parse --show-prefix) || refuse "not in a Git checkout: $root"
[ -z "$prefix" ] || refuse "not at a Git checkout root: $root"
revision=$(git rev-parse --verify HEAD) || refuse "cannot resolve source HEAD in $root"

pin="$home/config/primary-harness"
harness=${2:-}
if [ -e "$pin" ] || [ -L "$pin" ]; then
  [ -f "$pin" ] || refuse "not a file: $pin"
  configured=$(cat "$pin") || refuse "cannot read $pin"
  [ -z "$harness" ] || [ "$harness" = "$configured" ] || refuse "harness argument disagrees with $pin"
  harness=$configured
fi
case "$harness" in
  claude|codex|opencode|pi|pi-signed|grok|kimi|cursor|omp|agy) ;;
  *) refuse 'select a supported primary harness in config/primary-harness or see --help' ;;
esac

state="$home/state"
if [ -e "$state" ] || [ -L "$state" ]; then
  [ -d "$state" ] && [ -x "$state" ] || refuse "cannot inspect session lock in $state"
fi
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"
fm_session_lock_inspect "$state"
case "$FM_LOCK_INSPECT_STATE" in
  free) [ ! -L "$state/.lock" ] || refuse "cannot verify session lock: $state/.lock" ;;
  stale) ;;
  held) refuse "primary still holds the session lock (PID $FM_LOCK_INSPECT_PID); quit it normally first" ;;
  *) refuse "cannot verify that the session lock is free: $state/.lock" ;;
esac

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
