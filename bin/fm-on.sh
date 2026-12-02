#!/usr/bin/env bash
# Execute one tracked Firstmate command in a configured remote secondmate home.
#
# Usage:
#   fm-on.sh [--stdin] <secondmate-id|unambiguous-ssh-alias> <fm-command> [args...]
#
# Routes come only from remote records in data/secondmates.md. A record names an
# SSH config alias, remote Firstmate code root, and remote FM_HOME. A host alias
# may be used directly only when exactly one record selects it; an ambiguous
# alias is refused. The command must be a genuine executable in this checkout's
# bin/fm-*.sh namespace. No per-command table exists.
#
# argv is encoded as one NUL-delimited stream and passed through the fixed
# fm-remote-entrypoint.sh. The remote command's stdin is /dev/null by default,
# because remote staging captures stdin to EOF and an open caller stream would
# block staging indefinitely; a payload caller passes --stdin to forward its
# own stream as the job's bounded input. stdout and stderr remain separate, and
# ssh's exit status is returned unchanged. OpenSSH never receives an auto-retry
# instruction here. Exit 255 therefore means unavailable transport or unknown
# remote completion and must be reconciled by the semantic caller, never
# blindly repeated by this layer.
#
# The SSH alias keeps normal public-key and strict host-key policy in ~/.ssh.
# This command explicitly disables agent forwarding, forwarding setup, and
# configured SendEnv patterns. The shared fm-remote-job-lib.sh header owns
# the remote command's child environment contract.
#
# ServerAliveInterval/ServerAliveCountMax arm dead-peer detection so a vanished
# peer (a reboot, a dropped link) becomes a bounded ssh failure (exit 255)
# instead of an indefinite hang on a half-open TCP connection. The remote
# sshd answers keepalive probes independently of whatever the remote command
# is doing, so a legitimately long-but-alive remote command is never falsely
# killed. FM_SSH_ALIVE_INTERVAL and FM_SSH_ALIVE_COUNT_MAX override the
# defaults (15 seconds and 3, respectively); the worst-case detection window
# is roughly interval * count.
# ConnectTimeout (default 15 s, overridden by FM_SSH_CONNECT_TIMEOUT) bounds
# TCP connect and banner exchange so an unreachable or offline host fails fast.
# Nonempty overrides must be positive integers; unset or empty values use the
# defaults.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
REG="$DATA/secondmates.md"
PROTOCOL=1

# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"

die() { printf 'error: %s\n' "$1" >&2; exit 1; }
usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

encode_base64() {
  base64 | tr -d '\n'
}

STDIN_MODE=closed
if [ "${1:-}" = --stdin ]; then
  STDIN_MODE=caller
  shift
fi
[ "$#" -ge 2 ] || usage
ROUTE=$1
COMMAND=$2
shift 2

case "$ROUTE" in ''|-*|*[!A-Za-z0-9._-]*) die "remote route must be a safe secondmate id or SSH alias: $ROUTE" ;; esac
case "$COMMAND" in
  fm-*.sh) ;;
  *) die "remote command must be a basename in the fm-*.sh namespace: $COMMAND" ;;
esac
case "$COMMAND" in */*|*..*) die "remote command must not contain a path or traversal: $COMMAND" ;; esac
LOCAL_COMMAND="$FM_ROOT/bin/$COMMAND"
[ -f "$LOCAL_COMMAND" ] && [ ! -L "$LOCAL_COMMAND" ] && [ -x "$LOCAL_COMMAND" ] \
  || die "remote command is not a genuine tracked executable in this Firstmate checkout: $COMMAND"
git -C "$FM_ROOT" ls-files --error-unmatch "bin/$COMMAND" >/dev/null 2>&1 \
  || die "remote command is not tracked by this Firstmate checkout: $COMMAND"
[ -f "$REG" ] && [ ! -L "$REG" ] || die "no safe secondmate registry at $REG"

MATCHES=0
HOST=
ROOT=
HOME_PATH=
SESSION=
ROUTE_LINE=
ROUTE_ID=
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in '- '*) ;; *) continue ;; esac
  secondmate_registry_parse_line "$line" || die "malformed secondmate registry entry: $line"
  [ "$SECONDMATE_REGISTRY_REMOTE" -eq 1 ] || continue
  if [ "$SECONDMATE_REGISTRY_ID" = "$ROUTE" ] || [ "$SECONDMATE_REGISTRY_HOST" = "$ROUTE" ]; then
    MATCHES=$((MATCHES + 1))
    HOST=$SECONDMATE_REGISTRY_HOST
    ROOT=$SECONDMATE_REGISTRY_ROOT
    HOME_PATH=$SECONDMATE_REGISTRY_HOME
    SESSION=$SECONDMATE_REGISTRY_SESSION
    ROUTE_ID=$SECONDMATE_REGISTRY_ID
    ROUTE_LINE=$line
  fi
done < "$REG"
[ "$MATCHES" -gt 0 ] || die "no remote secondmate or SSH alias matches '$ROUTE'"
[ "$MATCHES" -eq 1 ] || die "remote route '$ROUTE' is ambiguous across $MATCHES configured secondmates; use a secondmate id"
case "$HOST" in ''|-*|*[!A-Za-z0-9._-]*) die "configured SSH alias is unsafe: $HOST" ;; esac
case "$ROOT" in /*) ;; *) die "configured remote root is not absolute: $ROOT" ;; esac
case "$HOME_PATH" in /*) ;; *) die "configured remote home is not absolute: $HOME_PATH" ;; esac
case "$ROOT$HOME_PATH" in *$'\n'*|*$'\r'*|*$'\t'*) die "configured remote root or home contains control characters" ;; esac
for configured_path in "$ROOT" "$HOME_PATH"; do
  case "/$configured_path/" in */../*|*/./*) die "configured remote root or home contains traversal components" ;; esac
  case "$configured_path" in *'//'*) die "configured remote root or home contains an empty path component" ;; esac
done

[ -z "${FM_REMOTE_EXPECTED_ROUTE_LINE:-}" ] || [ "$FM_REMOTE_EXPECTED_ROUTE_LINE" = "$ROUTE_LINE" ] \
  || die "remote route changed during operation; preserving records"

# Route identity is checked here for every caller, including file-only update
# and recovery paths. Never let a changed registry redirect a recorded endpoint.
MIGRATION_BASE="${FM_STATE_OVERRIDE:-$FM_HOME/state}/.remote-session-migration-$ROUTE_ID"
if [ -f "$MIGRATION_BASE/active" ]; then
  MIGRATION_OP=$(<"$MIGRATION_BASE/active")
  case "$MIGRATION_OP" in ''|*[!A-Za-z0-9._-]*) die 'unsafe relocation intent' ;; esac
  MIGRATION_INTENT="$MIGRATION_BASE/$MIGRATION_OP"
  if [ ! -f "$MIGRATION_INTENT/complete" ]; then
    [ -d "$MIGRATION_INTENT" ] && [ ! -L "$MIGRATION_INTENT" ] && [ "${FM_REMOTE_MIGRATION_INTENT:-}" = "$MIGRATION_INTENT" ] \
      || die "route has an incomplete relocation; re-run fm-remote-session-migrate.sh with the original target"
  fi
fi
PARENT_META="${FM_STATE_OVERRIDE:-$FM_HOME/state}/$ROUTE_ID.meta"
[ -z "${FM_REMOTE_EXPECTED_PARENT_BINDING:-}" ] || [ "$(secondmate_registry_parent_binding "$PARENT_META")" = "$FM_REMOTE_EXPECTED_PARENT_BINDING" ] \
  || die "parent remote binding changed before transport; preserving records"
if [ -e "$PARENT_META" ] || [ -L "$PARENT_META" ]; then
  PARENT_BINDING=$(secondmate_registry_parent_binding "$PARENT_META") || die "invalid parent binding"
  secondmate_registry_parent_matches "$PARENT_META" "$ROUTE_ID" "$HOST" "$ROOT" "$HOME_PATH" "$SESSION" \
    || die "$SECONDMATE_REGISTRY_ERROR"
fi
[ -z "${FM_SEND_EXPECTED_REMOTE_SESSION:-}" ] || [ "$FM_SEND_EXPECTED_REMOTE_SESSION" = "$SESSION" ] \
  || die "remote route session changed before transport"
EXPECTED_BACKEND=
EXPECTED_TARGET=
if [ -n "${PARENT_BINDING:-}" ]; then
  EXPECTED_BACKEND=$(secondmate_registry_meta_field "$PARENT_META" remote_backend || true)
  [ -n "$EXPECTED_BACKEND" ] || EXPECTED_BACKEND=herdr
  EXPECTED_TARGET=$(secondmate_registry_meta_field "$PARENT_META" remote_target) || die "parent endpoint target is missing"
  [ -n "$EXPECTED_TARGET" ] || die "parent endpoint target is empty"
fi
if [ "$SESSION" != "$FM_REMOTE_HERDR_LEGACY_SESSION" ]; then
  case "$COMMAND" in
    fm-remote-file.sh) set -- file "$ROUTE_ID" "$@"; COMMAND=fm-remote-secondmate-control.sh ;;
    fm-remote-inherit.sh) set -- inherit "$ROUTE_ID" "$@"; COMMAND=fm-remote-secondmate-control.sh ;;
  esac
elif [ "${FM_REMOTE_INHERIT_BIND_WRITES:-0}" = 1 ] && [ "$COMMAND" = fm-remote-inherit.sh ]; then
  case "${1:-}" in
    put|absent) set -- inherit "$ROUTE_ID" "$@"; COMMAND=fm-remote-secondmate-control.sh ;;
  esac
fi
case "$COMMAND" in
  fm-remote-doctor.sh|fm-remote-secondmate-control.sh|fm-remote-home-provision.sh|fm-remote-delta-read.sh|fm-backlog-receive.sh|fm-public-followup-collect.sh|fm-x-followup.sh|fm-extension.sh|fm-startup-memory-budget.sh)
    SESSION_OPTION_ARGS=("$@")
    if [ "$COMMAND" = fm-remote-secondmate-control.sh ] && [ "${1:-}" = send ] && [ "$#" -ge 3 ]; then
      # A send's third argument is opaque message data, never an option.
      SESSION_OPTION_ARGS[2]=
    fi
    for arg in ${SESSION_OPTION_ARGS[@]+"${SESSION_OPTION_ARGS[@]}"}; do
      case "$arg" in --herdr-session|--herdr-session=*|--expected-backend|--expected-backend=*|--expected-target|--expected-target=*|--route-id|--route-id=*) die "route session cannot be overridden by a caller" ;; esac
    done
    if [ "$SESSION" != "$FM_REMOTE_HERDR_LEGACY_SESSION" ] && [ -n "$EXPECTED_TARGET" ]; then
      set -- --expected-backend "$EXPECTED_BACKEND" --expected-target "$EXPECTED_TARGET" "$@"
    fi
    if [ "$SESSION" != "$FM_REMOTE_HERDR_LEGACY_SESSION" ]; then
      if [ "$COMMAND" != fm-remote-secondmate-control.sh ]; then set -- --route-id "$ROUTE_ID" "$@"; fi
      set -- --herdr-session "$SESSION" "$@"
    fi
    ;;
esac
secondmate_registry_line_for_id "$REG" "$ROUTE_ID" && [ "$SECONDMATE_REGISTRY_LINE" = "$ROUTE_LINE" ] \
  || die "remote route changed before transport; preserving records"

ROOT_B64=$(printf '%s' "$ROOT" | encode_base64)
HOME_B64=$(printf '%s' "$HOME_PATH" | encode_base64)
ARGV_B64=$(printf '%s\0' "$COMMAND" "$@" | encode_base64)
SSH_BIN=${FM_SSH_BIN:-ssh}
CONNECT_TIMEOUT=${FM_SSH_CONNECT_TIMEOUT:-15}
ALIVE_INTERVAL=${FM_SSH_ALIVE_INTERVAL:-15}
ALIVE_COUNT_MAX=${FM_SSH_ALIVE_COUNT_MAX:-3}
case "$CONNECT_TIMEOUT" in ''|*[!0-9]*) die "FM_SSH_CONNECT_TIMEOUT must be a positive integer: $CONNECT_TIMEOUT" ;; esac
case "$ALIVE_INTERVAL" in ''|*[!0-9]*) die "FM_SSH_ALIVE_INTERVAL must be a positive integer: $ALIVE_INTERVAL" ;; esac
case "$ALIVE_COUNT_MAX" in ''|*[!0-9]*) die "FM_SSH_ALIVE_COUNT_MAX must be a positive integer: $ALIVE_COUNT_MAX" ;; esac
[ "$CONNECT_TIMEOUT" -gt 0 ] || die "FM_SSH_CONNECT_TIMEOUT must be a positive integer: $CONNECT_TIMEOUT"
[ "$ALIVE_INTERVAL" -gt 0 ] || die "FM_SSH_ALIVE_INTERVAL must be a positive integer: $ALIVE_INTERVAL"
[ "$ALIVE_COUNT_MAX" -gt 0 ] || die "FM_SSH_ALIVE_COUNT_MAX must be a positive integer: $ALIVE_COUNT_MAX"

if [ -n "${PARENT_BINDING:-}" ]; then
  [ "$(secondmate_registry_parent_binding "$PARENT_META")" = "$PARENT_BINDING" ] || die "parent binding changed before transport"
elif [ -e "$PARENT_META" ] || [ -L "$PARENT_META" ]; then
  die "parent binding appeared during route resolution; preserving records"
fi
secondmate_registry_line_for_id "$REG" "$ROUTE_ID" && [ "$SECONDMATE_REGISTRY_LINE" = "$ROUTE_LINE" ] \
  || die "remote route changed before transport; preserving records"
SSH_ARGS=(
  -o ForwardAgent=no
  -o ClearAllForwardings=yes
  -o 'SendEnv=-*'
  -o "ConnectTimeout=$CONNECT_TIMEOUT"
  -o "ServerAliveInterval=$ALIVE_INTERVAL"
  -o "ServerAliveCountMax=$ALIVE_COUNT_MAX"
  -- "$HOST" fm-remote-entrypoint.sh "$PROTOCOL" "$ROOT_B64" "$HOME_B64" "$ARGV_B64"
)
if [ "$STDIN_MODE" = caller ]; then
  exec "$SSH_BIN" "${SSH_ARGS[@]}"
fi
exec "$SSH_BIN" "${SSH_ARGS[@]}" < /dev/null
