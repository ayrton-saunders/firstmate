#!/usr/bin/env bash
# Portable command-pane ownership and remote-shaped routing regression.
set -euo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

work=$(fm_test_tmproot fm-command-pane)
mkdir -p "$work/bin" "$work/home/state"
export FLEET_FAKE="$work" PATH="$work/bin:$PATH"
export HERDR_ENV=1 HERDR_PANE_ID=w8:p1 HERDR_SESSION=harbour-fixture
export HERDR_SOCKET_PATH="$work/remote/endpoint.sock" FM_HOME="$work/home"
export FM_TASK_ID=ship FM_TASK_INBOX="$FM_HOME/state/ship.inbox"
export FAKE_SESSION=$HERDR_SESSION FAKE_SOCKET=$HERDR_SOCKET_PATH
unset FM_STATE_OVERRIDE
: > "$FM_HOME/state/ship.meta"
: > "$work/calls"
helper="$ROOT/bin/fm-command-pane.sh"
cat > "$work/bin/herdr" <<'EOF'
#!/usr/bin/env bash
set -eu
[ "$HERDR_SESSION" = "$FAKE_SESSION" ] && [ "$HERDR_SOCKET_PATH" = "$FAKE_SOCKET" ] || exit 80
if [ -n "$FAKE_SESSION" ]; then
  args=("$@"); n=$#
  [[ ${args[n-2]} == --session && ${args[n-1]} == "$FAKE_SESSION" ]] || exit 81
fi
printf '%s\n' "$1 $2 ${3:-}" >> "$FLEET_FAKE/calls"
parent='{"pane_id":"w8:p1","terminal_id":"parent","tab_id":"w8:t1","workspace_id":"w8"}'
row() {
  jq -cn --arg id "$1" --arg term "$2" '{pane_id:$id,terminal_id:$term,tab_id:"w8:t1",workspace_id:"w8"}'
}
case "$*" in
  'pane get w8:p1'*) jq -cn --argjson p "$parent" '{result:{pane:$p}}' ;;
  'pane layout --pane w8:p1'*) printf '%s\n' '{"result":{"layout":{"panes":[{"pane_id":"w8:p1","rect":{"width":120,"height":40}}]}}}' ;;
  'pane split --pane w8:p1 --direction right --cwd '*)
    [[ " $* " == *' --no-focus '* ]] || exit 82
    n=$(($(<"$FLEET_FAKE/count") + 1)); echo "$n" > "$FLEET_FAKE/count"
    row "w8:p$n" "child-$n" > "$FLEET_FAKE/pane-$n"
    [ ! -e "$FLEET_FAKE/lost-reply" ] || exit 1
    jq -c '{result:{pane:.}}' "$FLEET_FAKE/pane-$n"
    ;;
  'pane run '*) printf '%s\n' "$4" > "$FLEET_FAKE/command" ;;
  'pane read '*) [ "$4 $5 $6 $7" = '--source recent-unwrapped --lines 12' ]; echo 'command output' ;;
  'pane wait-output '*) [ "$4 $5 $6 $7" = '--match ready --timeout 5000' ]; echo 'matched' ;;
  'pane list'*)
    { printf '%s\n' "$parent"; for file in "$FLEET_FAKE"/pane-*; do [ ! -f "$file" ] || jq -c . "$file"; done; } \
      | jq -cs '{result:{type:"pane_list",panes:.}}'
    ;;
  'pane send-keys '*) [ "$4" = ctrl+c ] && [ "$3" != w8:p1 ] ;;
  'pane close '*)
    [ ! -e "$FLEET_FAKE/refuse-close" ] && [ "$3" != w8:p1 ] || exit 1
    rm -f -- "$FLEET_FAKE/pane-${3##*:p}"
    ;;
  *) exit 83 ;;
esac
EOF
chmod +x "$work/bin/herdr"
echo 1 > "$work/count"

for command in 'codex' 'env /opt/bin/claude -p hi' 'herdr agent start helper' 'bash -c gnhf'; do
  if "$helper" run -- sh -c "$command"; then fail "allowed agent launch: $command"; fi
done
if HERDR_PANE_ID='' "$helper" run -- ls; then fail 'allowed absent pane identity'; fi
[ ! -s "$work/calls" ] || fail 'refused command contacted Herdr'

first=$("$helper" run -- printf '%s\n' 'foo bar')
assert_equals "$(<"$work/command")" "'printf' '%s\n' 'foo bar'" 'argv arrived unquoted or changed'
second=$("$helper" run -- sleep 100)
[ "$first" != "$second" ] || fail 'multiple panes shared a handle'
assert_equals "$("$helper" read "$first" 12)" 'command output' 'read failed'
assert_equals "$("$helper" wait "$first" ready 5000)" 'matched' 'wait failed'
if "$helper" close w8:p1; then fail 'allowed close by raw parent ID'; fi
if "$helper" --home close "$first"; then fail 'allowed cross-scope close'; fi
"$helper" close "$first"
[ ! -e "$work/pane-2" ] && [ -e "$work/pane-3" ] || fail 'close did not target only the first command'
touch "$work/refuse-close"
if "$helper" cleanup "$FM_HOME/state" ship; then fail 'accepted unconfirmed close'; fi
[ -e "$work/pane-3" ] || fail 'fixture did not exercise failed close'
rm "$work/refuse-close"
HERDR_SESSION=unrelated HERDR_SOCKET_PATH=/wrong "$helper" cleanup "$FM_HOME/state" ship
[ ! -e "$work/pane-3" ] || fail 'cleanup used ambient route or failed to close the second pane'
"$helper" cleanup "$FM_HOME/state" ship
pass 'remote-shaped worker route supports multiple panes, wait/read, exact close and retryable cleanup'

export HERDR_SESSION='' FAKE_SESSION=''
unset FM_TASK_ID FM_TASK_INBOX
"$helper" --home run -- sleep 100 >/dev/null
"$helper" cleanup "$FM_HOME/state" @home
[ ! -e "$work/pane-4" ] || fail 'home cleanup failed with socket-only route'
touch "$work/lost-reply"
if "$helper" --home run -- sleep 100; then fail 'accepted lost split response'; fi
if "$helper" cleanup "$FM_HOME/state" @home; then fail 'lost split response did not hold the home'; fi
[ -e "$work/pane-5" ] || fail 'cleanup guessed a pane after split response was lost'
if grep -Eq 'pane (send-keys|close) w8:p1' "$work/calls"; then fail 'mutated the parent'; fi
pass 'socket-only home cleanup preserves uncertain ownership and never targets the parent'
