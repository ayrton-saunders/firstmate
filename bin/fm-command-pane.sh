#!/usr/bin/env bash
# Own visible command panes in the calling Herdr tab, without changing focus.
# Usage: fm-command-pane.sh [--home] run -- <command> [args...]
#        fm-command-pane.sh [--home] wait <handle> <literal> [timeout-ms]
#        fm-command-pane.sh [--home] read <handle> [lines]
#        fm-command-pane.sh [--home] close <handle>
# Workers use FM_TASK_ID / FM_TASK_INBOX; --home uses the session's FM_HOME.
# Internal lifecycle hook: cleanup <absolute-state-dir> <task-id|@home>.
# Each private ledger entry binds the route, creator terminal and child
# terminal. An empty entry means split outcome unknown; never guess its pane.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: fm-command-pane.sh [--home] run -- <command> [args...]
       fm-command-pane.sh [--home] wait <handle> <literal> [timeout-ms, default 120000]
       fm-command-pane.sh [--home] read <handle> [lines, default 120]
       fm-command-pane.sh [--home] close <handle>

Run returns a handle immediately, not the command's exit status.
Wait matches terminal text, including any command echo, not process exit.
Use foreground commands that are already permitted by your harness, not
commands requiring its sandbox or approval to be bypassed. Do not start any
agent, detach jobs, or move or repurpose a managed pane. The launch check
rejects recognizable agent commands; it cannot inspect what scripts do.
Leave a pane open for inspection, or close it to interrupt its foreground job.
Outside a Herdr pane this helper refuses rather than running invisibly.
EOF
}

die() { printf 'fm-command-pane: %s\n' "$*" >&2; exit 1; }
valid_scope() { [[ $1 =~ ^([a-zA-Z0-9][a-zA-Z0-9_-]*|@home)$ ]]; }
valid_pane() { [[ $1 =~ ^w[0-9]+:p[0-9]+$ ]]; }
positive() { [[ $1 =~ ^[1-9][0-9]*$ ]]; }

cli() {
  if [ -n "$session" ]; then
    HERDR_SESSION=$session HERDR_SOCKET_PATH=$socket herdr "$@" --session "$session"
  else
    HERDR_SESSION='' HERDR_SOCKET_PATH=$socket herdr "$@"
  fi
}

# Exact terminal identity prevents acting on a different pane after session
# replacement. An all-pane inventory also detects a terminal moved to a new ID.
lookup() {
  local result
  result=$(cli pane list) || return 1
  jq -ce --arg terminal "$1" '.result | select(.type == "pane_list") | .panes
    | select(type == "array" and all(.[]; (.pane_id | type) == "string" and (.terminal_id | type) == "string"))
    | map(select(.terminal_id == $terminal))' <<< "$result"
}

load_entry() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  entry=$(jq -ce 'select(type == "object" and
    ([.session,.socket,.parent,.pane,.terminal,.tab,.workspace] | all(.[]; type == "string")))' "$1") || return 1
  pane=$(jq -r .pane <<< "$entry")
  terminal=$(jq -r .terminal <<< "$entry")
  valid_pane "$pane" && [ -n "$terminal" ] || return 1
}

same_child() {
  jq -e --argjson entry "$entry" 'length == 1 and
    (.[0] | .pane_id == $entry.pane and .tab_id == $entry.tab and .workspace_id == $entry.workspace)' <<< "$1" >/dev/null
}

close_entry() {
  local matches
  matches=$(lookup "$terminal") || return 1
  if [ "$matches" != '[]' ]; then
    same_child "$matches" || return 1
    cli pane send-keys "$pane" ctrl+c >/dev/null || true
    matches=$(lookup "$terminal") || return 1
    if [ "$matches" != '[]' ]; then
      same_child "$matches" || return 1
      cli pane close "$pane" >/dev/null || true
      matches=$(lookup "$terminal") || return 1
      [ "$matches" = '[]' ] || return 1
    fi
  fi
  rm -f -- "$1"
}

route_valid() {
  { [ -z "$1" ] || [[ $1 =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ ]]; } &&
    { [ -z "$2" ] || [[ $2 == /* ]]; } && { [ -n "$1" ] || [ -n "$2" ]; }
}

[ "${1:-}" != --help ] || { usage; exit 0; }
if [ "${1:-}" = --instructions ]; then
  [ "$#" -eq 2 ] || die 'expected worker or home'
  prefix='' suffix=''
  if [ "$2" = home ]; then
    printf -v prefix 'FM_HOME=%q ' "${FM_HOME:?set FM_HOME}"
    suffix=' --home'
  fi
  printf 'In Herdr, load the Herdr skill before running a terminal command or shell script and use %s%q%s (see --help) so the command is visible beside you.\n' "$prefix" "$0" "$suffix"
  exit 0
fi

home_scope=0
if [ "${1:-}" = --home ]; then home_scope=1; shift; fi
op=${1:-}
[ "$#" -gt 0 ] || { usage >&2; exit 2; }
shift
if [ "$op" = cleanup ]; then
  [ "$#" -eq 2 ] || die 'expected cleanup <state-dir> <scope>'
  state=$1 scope=$2
else
  if [ "${HERDR_ENV:-}" != 1 ] || ! valid_pane "${HERDR_PANE_ID:-}"; then
    die 'no Herdr caller pane identity'
  fi
  session=${HERDR_SESSION:-} socket=${HERDR_SOCKET_PATH:-}
  route_valid "$session" "$socket" || die 'no usable Herdr session or socket identity'
  if [ "$home_scope" = 1 ]; then
    scope=@home
    state=${FM_STATE_OVERRIDE:-${FM_HOME:?set FM_HOME}/state}
    if [ -n "${FM_TASK_ID:-}" ] && [ "${FM_TASK_INBOX:-}" = "$state/$FM_TASK_ID.inbox" ]; then
      die 'workers must use their task ledger, not --home'
    fi
  else
    scope=${FM_TASK_ID:-}
    [[ "${FM_TASK_INBOX:-}" == /*/"$scope.inbox" ]] && [ "$scope" != @home ] || die 'no task inbox identity'
    state=${FM_TASK_INBOX%/*}
  fi
fi
if [[ $state != /* ]] || ! valid_scope "$scope"; then die 'invalid state or scope'; fi
if [ ! -d "$state" ] && [ "$op" = cleanup ]; then exit 0; fi
[ -d "$state" ] || die 'state directory is missing'

root=$(cd -- "${BASH_SOURCE[0]%/*}" && pwd -P)
# shellcheck source=bin/fm-wake-lib.sh
. "$root/fm-wake-lib.sh"
umask 077
ledger="$state/$scope.command-panes"
lock="$state/.$scope.command-panes.lock"
fm_lock_acquire_wait "$lock" || die "could not lock $ledger; retaining copy"
trap 'fm_lock_release "$lock"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ "$op" = cleanup ]; then
  [ -e "$ledger" ] || [ -L "$ledger" ] || exit 0
  [ -d "$ledger" ] && [ ! -L "$ledger" ] || die "unsafe ledger $ledger; retaining copy"
  for file in "$ledger"/*; do
    [ -e "$file" ] || [ -L "$file" ] || continue
    load_entry "$file" || die "unresolved pane entry $file; retaining copy"
    session=$(jq -r .session <<< "$entry")
    socket=$(jq -r .socket <<< "$entry")
    if ! route_valid "$session" "$socket" || ! close_entry "$file"; then
      die "cannot confirm closure of $pane in ${session:-$socket}; retaining copy and ledger $ledger"
    fi
  done
  rmdir -- "$ledger"
  exit
fi

[ ! -L "$ledger" ] || die 'unsafe pane ledger'
if [ "$scope" != @home ]; then
  [ -f "$state/$scope.meta" ] && [ ! -e "$state/.control-$scope.lock" ] && [ ! -L "$state/.control-$scope.lock" ] \
    || die 'task record missing or lifecycle operation in progress'
fi

case "$op" in
  run)
    if [ "$#" -lt 2 ] || [ "$1" != -- ]; then die 'expected run -- <command> [args...]'; fi
    shift
    [ -n "$1" ] || die 'empty command'
    # Check argv including common wrappers (env, exec, shell -c, package runners).
    # This is an accidental-launch guard, not a sandbox or a script interpreter.
    agent='(^|[^[:alnum:]_.-])(claude|codex|opencode|pi|omp|grok|kimi|cursor-agent|agent|herdr|gemini|agy|antigravity|muse|rovodev|devin|droid|commandcode|polytoken|cortex|kiro|kiro-cli|hermes|gnhf|acpx|fm-spawn\.sh)([^[:alnum:]_.-]|$)'
    for arg in "$@"; do
      [[ $arg != *[[:cntrl:]]* ]] || die 'control characters are not supported in pane commands'
      [[ ! $arg =~ $agent ]] || die 'agent-start commands are not allowed in command panes'
    done
    ;;
  read|wait|close)
    [[ ${1:-} =~ ^pane\.[a-zA-Z0-9]+$ ]] || die 'expected an owned pane handle'
    file=$ledger/$1
    shift
    load_entry "$file" || die 'unknown or unresolved pane handle'
    ;;
  *) usage >&2; exit 2 ;;
esac

parent=$(cli pane get "$HERDR_PANE_ID") || die 'cannot read the exact caller pane'
parent=$(jq -ce --arg id "$HERDR_PANE_ID" '.result.pane | select(.pane_id == $id and
  ([.terminal_id,.tab_id,.workspace_id] | all(.[]; type == "string" and length > 0)))' <<< "$parent") || die 'ambiguous caller pane'
owner=$(jq -r .terminal_id <<< "$parent")

case "$op" in
  run)
    layout=$(cli pane layout --pane "$HERDR_PANE_ID") || die 'cannot read caller layout'
    direction=$(jq -er --arg id "$HERDR_PANE_ID" '.result.layout.panes[] | select(.pane_id == $id) | .rect
      | select((.width | type) == "number" and (.height | type) == "number")
      | if .width >= 2 * .height then "right" else "down" end' <<< "$layout") || die 'caller layout is ambiguous'
    command_text=$(jq -nr '$ARGS.positional | @sh' --args -- "$@")
    [ -d "$ledger" ] || mkdir -- "$ledger"
    file=$(mktemp "$ledger/pane.XXXXXXXX")
    out=$(cli pane split --pane "$HERDR_PANE_ID" --direction "$direction" --cwd "$(pwd -P)" --no-focus) \
      || die "split not confirmed; retaining unresolved entry $file"
    record=$(jq -ce --arg session "$session" --arg socket "$socket" --argjson parent "$parent" '
      .result.pane | select(.pane_id != $parent.pane_id and .terminal_id != $parent.terminal_id and
        .tab_id == $parent.tab_id and .workspace_id == $parent.workspace_id)
      | select((.pane_id | test("^w[0-9]+:p[0-9]+$")) and (.terminal_id | type == "string" and length > 0))
      | {session:$session, socket:$socket, parent:$parent.terminal_id, pane:.pane_id,
         terminal:.terminal_id, tab:.tab_id, workspace:.workspace_id}' <<< "$out") \
      || die "split response ambiguous; retaining unresolved entry $file"
    printf '%s\n' "$record" > "$file"
    load_entry "$file" || die "could not verify ledger entry $file"
    printf '%s\n' "${file##*/}"
    cli pane run "$pane" "$command_text" >/dev/null || die 'command submission failed; pane remains in the ledger'
    ;;
  *)
    jq -e --arg s "$session" --arg k "$socket" --arg parent "$owner" \
      '.session == $s and .socket == $k and .parent == $parent' <<< "$entry" >/dev/null || die 'pane belongs to a different caller'
    case "$op" in
      close) [ "$#" -eq 0 ] || die 'unexpected close arguments'; close_entry "$file" || die 'cannot confirm pane closure'; exit ;;
      read)
        if [ "$#" -gt 1 ] || ! positive "${1:-120}"; then die 'expected a positive line count'; fi
        ;;
      wait)
        if [ "$#" -gt 2 ] || [ -z "${1:-}" ] || ! positive "${2:-120000}"; then
          die 'expected literal match and positive timeout'
        fi
        ;;
    esac
    if ! matches=$(lookup "$terminal") || ! same_child "$matches"; then die 'owned pane is missing or moved'; fi
    # A read or wait must not hold up teardown of a long-running pane.
    fm_lock_release "$lock"
    trap - EXIT
    if [ "$op" = read ]; then
      cli pane read "$pane" --source recent-unwrapped --lines "${1:-120}"
    else
      cli pane wait-output "$pane" --match "$1" --timeout "${2:-120000}"
    fi
    ;;
esac
