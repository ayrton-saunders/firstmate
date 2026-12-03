#!/usr/bin/env bash
# tests/fm-remote-secondmate-relaunch.test.sh - regression coverage for
# bin/fm-remote-secondmate-relaunch.sh: the parent-side tool an operator runs
# to move a remote secondmate onto a new harness, model, or effort.
#
# Reproduces the observed defect: running
# bin/fm-on.sh <id> fm-remote-secondmate-control.sh relaunch <id> <harness>
# <model> <effort> relaunches the agent on its host, but that host-local verb
# can only rewrite its own endpoint record. The parent's own state/<id>.meta
# kept naming the runtime the mate used to run. The wrapper drives the same
# host-local relaunch and then republishes this home's own record from the
# identity the host confirmed.
#
# The remote transport is faked at the SSH boundary, exactly as the other
# remote-secondmate suites fake it, rather than exercising a real host.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$ROOT/bin/fm-pr-lib.sh"

command -v perl >/dev/null 2>&1 || { echo "skip: perl not found"; exit 0; }

TMP=$(fm_test_tmproot fm-remote-secondmate-relaunch)
HOME_DIR="$TMP/home"
FAKEBIN=$(fm_fakebin "$TMP/fake")
REMOTE_HOME="$TMP/remote-home"
SIBLING_HOME="$TMP/sibling-home"
IOS_ROUTE_HOME=/srv/fm-home
SIBLING_ROUTE_HOME=/srv/sibling
mkdir -p "$HOME_DIR/data" "$HOME_DIR/state" "$HOME_DIR/config" "$REMOTE_HOME/config" "$SIBLING_HOME/config"

printf -- '- ios - iOS delivery (host: remote-mac; root: /srv/fm; home: %s; scope: iOS; projects: alpha; added 2026-08-01)\n' \
  "$IOS_ROUTE_HOME" > "$HOME_DIR/data/secondmates.md"

reset_meta() {
  local session=${1:-fm-remote}
  fm_write_meta "$HOME_DIR/state/ios.meta" \
    "window=remote:ios" \
    "endpoint_task_id=ios" \
    "worktree=$IOS_ROUTE_HOME" \
    "project=/srv/fm" \
    "harness=pi" \
    "kind=secondmate" \
    "mode=secondmate" \
    "yolo=off" \
    "model=openai-codex/gpt-5.6-sol" \
    "effort=medium" \
    "home=$IOS_ROUTE_HOME" \
    "projects=alpha" \
    "remote_host=remote-mac" \
    "remote_root=/srv/fm" \
    "remote_backend=herdr" \
    "remote_herdr_session=$session" \
    "remote_target=$session:w1:p1"
}

cat > "$FAKEBIN/fake-ssh" <<'SH'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do
  case "$1" in -o) shift 2 ;; --) shift; break ;; *) exit 90 ;; esac
done
host=$1
entry=$2
shift 2
[ "$host" = remote-mac ] || exit 91
[ "$entry" = fm-remote-entrypoint.sh ] || exit 92
wire_home=$(perl -MMIME::Base64=decode_base64 -e 'print decode_base64($ARGV[0])' "$3") || exit 92
case "$wire_home" in
  "$FM_FAKE_IOS_ROUTE_HOME") export FM_HOME="$FM_FAKE_REMOTE_HOME"; route_id=ios ;;
  "$FM_FAKE_SIBLING_ROUTE_HOME") export FM_HOME="$FM_FAKE_SIBLING_HOME"; route_id=sibling ;;
  *) printf 'unexpected remote home: %s\n' "$wire_home" >&2; exit 92 ;;
esac
argv=()
while IFS= read -r -d '' arg; do argv+=("$arg"); done < <(
  perl -MMIME::Base64=decode_base64 -e 'print decode_base64($ARGV[0])' "$4"
)
cmd=${argv[0]}
set -- "${argv[@]:1}"
session=fm-remote
while [ "$#" -ge 2 ]; do
  case "$1" in
    --herdr-session) session=$2; shift 2 ;;
    --expected-backend|--expected-target|--route-id) shift 2 ;;
    *) break ;;
  esac
done
action=${1:-}
id=${2:-}
export FM_REMOTE_JOB_ACTIVE=1
if [ "$FM_FAKE_RELAUNCH_MODE" = fail-push ] && { [ "$action" = put ] || [ "${3:-}" = put ]; }; then
  echo 'injected inheritance failure' >&2
  exit 1
fi
if [ "$cmd" = fm-remote-inherit.sh ]; then
  exec "$FM_FAKE_INHERIT" "${argv[@]:1}"
fi
[ "$cmd" = fm-remote-secondmate-control.sh ] || exit 93
if [ "$FM_FAKE_RELAUNCH_MODE" = historical-counter ]; then
  if [ -n "$FM_TEST_HISTORICAL_PEER" ]; then
    FM_FAKE_CONTROL="$FM_TEST_HISTORICAL_PEER/bin/fm-remote-secondmate-control.sh"
  elif [ "$action" = inherit-generation ]; then
    # Historical control returns usage for the unknown verb.
    printf 'Host-local lifecycle control for the remote secondmate home selected by fm-on.\n\nUsage (an optional route-owned --herdr-session NAME precedes the command):\n'
    exit 2
  fi
fi
if { [ "$action" != relaunch ] && [ "$action" != send-stdin ]; } || [ "$(<"$FM_HOME/.fm-secondmate-home")" != "$id" ]; then
  exec "$FM_FAKE_CONTROL" "${argv[@]:1}"
fi
[ "$id" = "$route_id" ] || exit 94
if [ "$action" = send-stdin ]; then
  : > "$FM_HOME/reread-attempted"
  exit 1
fi
harness=$3 model=$4 effort=$5
if [ -f "$FM_HOME/config/codex-approval-mode" ]; then
  cp "$FM_HOME/config/codex-approval-mode" "$FM_HOME/approval-at-relaunch"
else
  printf 'absent\n' > "$FM_HOME/approval-at-relaunch"
fi
case "$FM_FAKE_RELAUNCH_MODE" in
  refuse)
    printf 'error: unverified remote secondmate harness: %s\n' "$harness" >&2
    exit 1
    ;;
  confirm-other)
    harness=claude
    model=claude-opus-5-5
    effort=medium
    ;;
esac
printf 'relaunched %s harness=%s from=pi model=%s effort=%s backend=herdr endpoint=%s:w1:p1 worktree=%s\n' \
  "$id" "$harness" "$model" "$effort" "$session" "$wire_home"
printf 'schema=fm-remote-secondmate-control.v1\n'
printf 'backend=herdr\n'
printf 'target=%s:w1:p1\n' "$session"
printf 'herdr_session=%s\n' "$session"
printf 'harness=%s\n' "$harness"
printf 'model=%s\n' "$model"
printf 'effort=%s\n' "$effort"
SH
chmod +x "$FAKEBIN/fake-ssh"

run_relaunch() {  # <args...>
  env FM_HOME="$HOME_DIR" FM_SSH_BIN="$FAKEBIN/fake-ssh" \
    FM_FAKE_RELAUNCH_MODE="${FM_FAKE_RELAUNCH_MODE:-}" FM_TEST_HISTORICAL_PEER="${FM_TEST_HISTORICAL_PEER:-}" \
    FM_FAKE_INHERIT="$ROOT/bin/fm-remote-inherit.sh" FM_FAKE_CONTROL="$ROOT/bin/fm-remote-secondmate-control.sh" \
    FM_FAKE_IOS_ROUTE_HOME="$IOS_ROUTE_HOME" FM_FAKE_REMOTE_HOME="$REMOTE_HOME" \
    FM_FAKE_SIBLING_ROUTE_HOME="$SIBLING_ROUTE_HOME" FM_FAKE_SIBLING_HOME="$SIBLING_HOME" \
    FM_INHERITABLE_CONFIG=codex-approval-mode FM_SEND_SETTLE=0 \
    "$ROOT/bin/fm-remote-secondmate-relaunch.sh" "$@" 2>&1
}

# --- relaunch sees inherited changes and removals, and refuses a failed push ---
reset_meta
printf 'ios\n' > "$REMOTE_HOME/.fm-secondmate-home"
mkdir -p "$REMOTE_HOME/state/parent-route" "$REMOTE_HOME/bin" "$REMOTE_HOME/data"
touch "$REMOTE_HOME/AGENTS.md"
fm_write_meta "$REMOTE_HOME/state/parent-route/ios.meta" \
  'kind=secondmate' 'endpoint_task_id=ios' 'backend=herdr' \
  'herdr_session=fm-remote' 'window=fm-remote:p1' 'herdr_workspace_id=w1' 'herdr_tab_id=t1' 'herdr_pane_id=p1' \
  'project=/srv/fm' \
  "home=$REMOTE_HOME" "worktree=$REMOTE_HOME" 'harness=codex'
printf 'sibling\n' > "$SIBLING_HOME/.fm-secondmate-home"
printf -- '- sibling - Other delivery (host: remote-mac; root: /srv/fm; home: %s; scope: other; projects: alpha; added 2026-08-01)\n' \
  "$SIBLING_ROUTE_HOME" >> "$HOME_DIR/data/secondmates.md"
fm_write_meta "$HOME_DIR/state/sibling.meta" \
  'window=remote:sibling' 'endpoint_task_id=sibling' 'kind=secondmate' \
  "home=$SIBLING_ROUTE_HOME" "worktree=$SIBLING_ROUTE_HOME" \
  'remote_host=remote-mac' 'remote_root=/srv/fm' 'remote_backend=herdr' \
  'remote_herdr_session=fm-remote' 'remote_target=fm-remote:w2:p2'
printf 'bypass\n' > "$SIBLING_HOME/config/codex-approval-mode"

assert_sibling_unchanged() {
  grep -Fxq bypass "$SIBLING_HOME/config/codex-approval-mode" || fail 'relaunch changed the same-host sibling approval mode'
  assert_absent "$SIBLING_HOME/approval-at-relaunch" 'relaunch reached the same-host sibling'
}

printf 'bypass\n' > "$REMOTE_HOME/config/codex-approval-mode"
printf 'approve-for-m\n' > "$HOME_DIR/config/codex-approval-mode"
OUT=$(run_relaunch ios claude - -); RC=$?
expect_code 4 "$RC" "invalid inherited approval must refuse relaunch: $OUT"
assert_contains "$OUT" 'invalid inherited config/codex-approval-mode' 'refusal identifies the invalid setting'
assert_absent "$REMOTE_HOME/approval-at-relaunch" 'invalid approval reached host relaunch'
grep -Fxq bypass "$REMOTE_HOME/config/codex-approval-mode" || fail 'invalid approval reached the receiver'

# A restored legacy route still agrees with the parent record even though the
# host has seeded the old path for someone else. The host marker owns the ID.
printf 'sibling\n' > "$REMOTE_HOME/.fm-secondmate-home"
printf 'approve-for-me\n' > "$HOME_DIR/config/codex-approval-mode"
STALE_OUT=$(run_relaunch ios codex - -); STALE_RC=$?
STALE_APPROVAL=$(<"$REMOTE_HOME/config/codex-approval-mode")
printf 'ios\n' > "$REMOTE_HOME/.fm-secondmate-home"
printf 'bypass\n' > "$REMOTE_HOME/config/codex-approval-mode"

# Save a typo on the first retry of a real, contended sender lock. The valid
# value was present at invocation, but only the bytes being sent count.
FM_HOME="$HOME_DIR" . "$ROOT/bin/fm-wake-lib.sh"
. "$ROOT/bin/fm-secondmate-nudge-lib.sh"
LOCK=$(fm_remote_inherit_transaction_lock_path "$HOME_DIR/state" ios)
fm_lock_acquire_wait "$LOCK" || fail 'could not hold sender transaction lock'
cat > "$FAKEBIN/sleep" <<'SH'
#!/usr/bin/env bash
if [ "$1" = 0.1 ] && [ ! -f "$FM_TEST_LOCK_WAIT" ]; then
  printf 'approve-for-m\n' > "$FM_TEST_APPROVAL_FILE"
  : > "$FM_TEST_LOCK_WAIT"
fi
exec /bin/sleep "$@"
SH
chmod +x "$FAKEBIN/sleep"
PATH="$FAKEBIN:$PATH" FM_TEST_LOCK_WAIT="$TMP/lock-wait" \
  FM_TEST_APPROVAL_FILE="$HOME_DIR/config/codex-approval-mode" \
  run_relaunch ios codex - - > "$TMP/concurrent.out" &
RELAUNCH_PID=$!
for ((attempt=0; attempt<100; attempt++)); do
  [ ! -f "$TMP/lock-wait" ] || break
  /bin/sleep 0.1
done
fm_lock_release "$LOCK"
wait "$RELAUNCH_PID"; RACE_RC=$?
RACE_OUT=$(<"$TMP/concurrent.out")
[ -f "$TMP/lock-wait" ] || fail "relaunch did not wait for the sender lock: $RACE_OUT"
RACE_APPROVAL=$(<"$REMOTE_HOME/config/codex-approval-mode")
if [ "$STALE_RC:$STALE_APPROVAL" != 4:bypass ] || [ "$RACE_RC:$RACE_APPROVAL" != 4:bypass ]; then
  fail "expected both relaunches to refuse without writing; stale: $STALE_RC/$STALE_APPROVAL ($STALE_OUT); edit: $RACE_RC/$RACE_APPROVAL ($RACE_OUT)"
fi
assert_contains "$STALE_OUT" 'remote home belongs to sibling, not ios' 'refusal identifies the stale legacy route'
assert_contains "$RACE_OUT" 'invalid inherited config/codex-approval-mode' 'refusal identifies the invalid staged setting'
assert_absent "$REMOTE_HOME/approval-at-relaunch" 'invalid staged approval reached host relaunch'
pass 'stale legacy ownership and invalid edits during lock contention refuse before transfer'

printf 'approve-for-me\n' > "$HOME_DIR/config/codex-approval-mode"
OUT=$(FM_REMOTE_INHERIT_PUSH_JOBS=00 run_relaunch ios codex - -); RC=$?
expect_code 4 "$RC" "a zero job count must refuse relaunch: $OUT"
assert_contains "$OUT" 'FM_REMOTE_INHERIT_PUSH_JOBS must not be zero' 'refusal identifies the job count'
assert_absent "$REMOTE_HOME/approval-at-relaunch" 'a false-success push reached host relaunch'
OUT=$(run_relaunch ios codex - -); RC=$?
expect_code 0 "$RC" "a remote relaunch with an inherited change should succeed"$'\n'"$OUT"
grep -Fxq 'approve-for-me' "$REMOTE_HOME/approval-at-relaunch" \
  || fail "the changed approval mode was not in place at relaunch"
assert_absent "$REMOTE_HOME/reread-attempted" 'relaunch must not depend on delivery to the outgoing agent'
assert_absent "$HOME_DIR/state/.secondmate-nudge-pending/ios.pending" 'a confirmed replacement must discharge the persisted reread obligation'
assert_sibling_unchanged
pass "a remote relaunch sees the changed inherited approval mode"

rm -f "$HOME_DIR/config/codex-approval-mode" "$REMOTE_HOME/approval-at-relaunch"
OUT=$(run_relaunch ios codex - -); RC=$?
expect_code 0 "$RC" "a remote relaunch with an inherited removal should succeed"$'\n'"$OUT"
grep -Fxq 'absent' "$REMOTE_HOME/approval-at-relaunch" \
  || fail "the removed approval mode was still in place at relaunch"
assert_sibling_unchanged
pass "a remote relaunch sees removal of the inherited approval mode"

# A restored sender must advance beyond the receiver's committed floor before
# relaunch, as specified in docs/remote-secondmates.md. A query treated as
# floor zero would leave the receiver on bypass and prevent launch.
cp "$HOME_DIR/data/secondmates.md" "$TMP/legacy-registry"
printf -- '- ios - iOS delivery (host: remote-mac; root: /srv/fm; home: %s; session: Fleet.A; scope: iOS; projects: alpha; added 2026-08-01)\n' \
  "$IOS_ROUTE_HOME" > "$HOME_DIR/data/secondmates.md"
reset_meta Fleet.A
cp "$REMOTE_HOME/state/parent-route/ios.meta" "$TMP/legacy-endpoint"
fm_write_meta "$REMOTE_HOME/state/parent-route/ios.meta" \
  'kind=secondmate' 'endpoint_task_id=ios' 'backend=herdr' \
  'herdr_session=Fleet.A' 'window=Fleet.A:w1:p1' 'herdr_workspace_id=w1' 'herdr_tab_id=t1' 'herdr_pane_id=w1:p1' \
  'project=/srv/fm' "home=$REMOTE_HOME" "worktree=$REMOTE_HOME" 'harness=codex'
printf 'bypass\n' > "$TMP/bypass"
HASH=$(shasum -a 256 "$TMP/bypass"); HASH=${HASH%% *}
for mode in current historical-counter; do
  FM_HOME="$REMOTE_HOME" FM_REMOTE_COMMAND_SESSION=Fleet.A FM_REMOTE_ROUTE_ID=ios \
    FM_INHERITABLE_CONFIG=codex-approval-mode "$ROOT/bin/fm-remote-inherit.sh" \
    put config/codex-approval-mode 7 "$HASH" 40 < "$TMP/bypass" || fail 'could not seed receiver generation 40'
  printf '1\n' > "$HOME_DIR/state/.remote-inherit-ios.generation"
  printf 'approve-for-me\n' > "$HOME_DIR/config/codex-approval-mode"
  rm -f "$REMOTE_HOME/approval-at-relaunch"
  OUT=$(FM_FAKE_RELAUNCH_MODE="$mode" run_relaunch ios codex - -); RC=$?
  expect_code 0 "$RC" "$mode named-session relaunch should recover the sender counter: $OUT"
  grep -Fxq approve-for-me "$REMOTE_HOME/approval-at-relaunch" || fail "$mode named-session relaunch saw stale approval"
  RECOVERED=$(<"$HOME_DIR/state/.remote-inherit-ios.generation")
  [ "$RECOVERED" = 41 ] || fail "$mode sender did not persist generation 41 (got $RECOVERED)"
  rm -f "$REMOTE_HOME/config/.fm-inherit-codex-approval-mode.generation" \
    "$REMOTE_HOME/data/.fm-inherit-captain-shared.md.generation"
done
mv "$TMP/legacy-registry" "$HOME_DIR/data/secondmates.md"
mv "$TMP/legacy-endpoint" "$REMOTE_HOME/state/parent-route/ios.meta"
reset_meta
assert_sibling_unchanged
pass 'named-session relaunch advances beyond the committed receiver generation'

rm -f "$REMOTE_HOME/approval-at-relaunch"
printf 'approve-for-me\n' > "$HOME_DIR/config/codex-approval-mode"
cp "$HOME_DIR/state/ios.meta" "$TMP/ios-before-push-failure.meta"
OUT=$(FM_FAKE_RELAUNCH_MODE=fail-push run_relaunch ios claude - -); RC=$?
[ "$RC" -ne 0 ] || fail "a failed config push must refuse the relaunch"
assert_contains "$OUT" 'inherited config push failed for ios; relaunch not attempted' \
  "the failure should explain why the mate did not relaunch"
assert_contains "$OUT" 'injected inheritance failure' "the push failure reason should reach the caller"
assert_absent "$REMOTE_HOME/approval-at-relaunch" "a failed config push reached the host relaunch"
fm_secondmate_remote_nudge_owed "$HOME_DIR/state" ios || fail 'a failed push lost its persisted reread obligation'
cmp -s "$TMP/ios-before-push-failure.meta" "$HOME_DIR/state/ios.meta" \
  || fail "a failed config push must not touch the parent's route record"
rm -f "$HOME_DIR/config/codex-approval-mode"
pass "a failed inherited config push refuses remote relaunch"

# --- a successful relaunch republishes the parent's own route record --------
reset_meta
OUT=$(run_relaunch ios claude claude-opus-5-5 medium); RC=$?
expect_code 0 "$RC" "a confirmed remote relaunch should succeed"$'\n'"$OUT"
assert_contains "$OUT" "relaunched ios harness=claude" \
  "the wrapper should still print the host's own confirmation line"
assert_grep 'harness=claude' "$HOME_DIR/state/ios.meta" \
  "the parent record did not pick up the confirmed harness"
assert_grep 'model=claude-opus-5-5' "$HOME_DIR/state/ios.meta" \
  "the parent record did not pick up the confirmed model"
assert_grep 'effort=medium' "$HOME_DIR/state/ios.meta" \
  "the parent record did not pick up the confirmed effort"
assert_no_grep 'harness=pi' "$HOME_DIR/state/ios.meta" \
  "the stale runtime should not still be recorded"
assert_no_grep 'model=openai-codex/gpt-5.6-sol' "$HOME_DIR/state/ios.meta" \
  "the stale model should not still be recorded"
assert_grep 'remote_host=remote-mac' "$HOME_DIR/state/ios.meta" \
  "unrelated route fields must survive the update"
assert_grep 'window=remote:ios' "$HOME_DIR/state/ios.meta" \
  "unrelated identity fields must survive the update"
pass "a successful remote relaunch republishes the parent's harness, model, and effort"

# --- the parent records what the host confirmed, not what it was asked ------
reset_meta
FM_FAKE_RELAUNCH_MODE=confirm-other
OUT=$(run_relaunch ios default default default); RC=$?
unset FM_FAKE_RELAUNCH_MODE
expect_code 0 "$RC" "a relaunch whose host resolves a different identity should succeed"$'\n'"$OUT"
assert_grep 'harness=claude' "$HOME_DIR/state/ios.meta" \
  "the parent record should follow the host's confirmed harness"
assert_grep 'model=claude-opus-5-5' "$HOME_DIR/state/ios.meta" \
  "the parent record should follow the host's confirmed model"
assert_no_grep 'harness=default' "$HOME_DIR/state/ios.meta" \
  "the parent record must not keep the unresolved request"
pass "a remote relaunch records the identity the host confirmed"

# --- a refused relaunch leaves the parent's record untouched -----------------
reset_meta
cp "$HOME_DIR/state/ios.meta" "$TMP/ios-before-refusal.meta"
FM_FAKE_RELAUNCH_MODE=refuse
OUT=$(run_relaunch ios notaharness - -); RC=$?
unset FM_FAKE_RELAUNCH_MODE
[ "$RC" -ne 0 ] || fail "a refused host relaunch must not be reported as successful"
assert_contains "$OUT" "unverified remote secondmate harness" \
  "the refusal reason should reach the caller"
cmp -s "$TMP/ios-before-refusal.meta" "$HOME_DIR/state/ios.meta" \
  || fail "a refused relaunch must not touch the parent's record"
pass "a refused remote relaunch leaves the parent's record untouched"

# --- a local (non-remote) secondmate is refused, not silently mishandled ----
fm_write_meta "$HOME_DIR/state/local1.meta" \
  "window=firstmate:fm-local1" "endpoint_task_id=local1" \
  "worktree=/srv/local1" "project=/srv/local1" "harness=codex" \
  "kind=secondmate" "mode=secondmate" "yolo=off" "home=/srv/local1"
OUT=$(run_relaunch local1 claude - -); RC=$?
[ "$RC" -ne 0 ] || fail "a local secondmate must not be accepted by the remote relaunch tool"
assert_contains "$OUT" "not a remotely placed secondmate" \
  "the refusal should explain the tool this task needs instead"
pass "a local secondmate is refused by the remote relaunch tool"

# --- a relaunch keeps an already-armed PR poll authenticating ---------------
# fm-pr-check.sh now refuses to arm a poll on a kind=secondmate record, but a
# record armed before that refusal can still carry the block until the
# watcher retires it. fm-pr-check.sh wrote pr= (and, when a forge head was
# readable, pr_head=) as the LAST lines of the record, and
# fm_pr_metadata_identity_parse treats any other key appearing after pr= as
# invalid, so this wrapper must not append its harness=/model=/effort= lines
# after that identity block. The fixture is seeded the way such a record was
# really written: pr= appended last to the meta, then the poll artifacts
# published through the same fm_pr_poll_prepare/fm_pr_poll_publish_prepared
# pair fm-pr-check.sh uses, since the refused entry point cannot arm it.
reset_meta
printf 'pr=https://github.com/example/repo/pull/1\n' >> "$HOME_DIR/state/ios.meta" \
  || fail "could not write the pr= identity for the relaunch-ordering test"
fm_pr_poll_prepare "$HOME_DIR/state" ios github \
  https://github.com/example/repo/pull/1 github.com example/repo 1 \
  "$ROOT/bin/fm-pr-poll.sh" \
  || fail "could not prepare the PR poll fixture for the relaunch-ordering test"
fm_pr_poll_publish_prepared \
  || fail "could not publish the PR poll fixture for the relaunch-ordering test"
fm_pr_poll_artifacts_valid "$HOME_DIR/state" ios "$ROOT/bin/fm-pr-poll.sh" \
  || fail "PR poll fixture did not authenticate before the relaunch"
OUT=$(run_relaunch ios claude claude-opus-5-5 medium); RC=$?
expect_code 0 "$RC" "a confirmed remote relaunch should succeed with an armed PR poll"$'\n'"$OUT"
fm_pr_poll_artifacts_valid "$HOME_DIR/state" ios "$ROOT/bin/fm-pr-poll.sh" \
  || fail "a remote relaunch broke PR poll authentication by writing harness/model/effort after pr="
pass "a remote relaunch keeps an already-armed PR poll authenticating"

reset_meta
awk '!/^remote_backend=/' "$HOME_DIR/state/ios.meta" > "$HOME_DIR/state/ios.meta.next"
mv "$HOME_DIR/state/ios.meta.next" "$HOME_DIR/state/ios.meta"
OUT=$(run_relaunch ios claude claude-opus-5-5 medium); RC=$?
expect_code 0 "$RC" "a fully proved pre-Rex parent should retain relaunch compatibility"$'\n'"$OUT"
assert_grep 'harness=claude' "$HOME_DIR/state/ios.meta" "legacy relaunch did not publish the confirmed runtime"
if grep -q '^remote_backend=' "$HOME_DIR/state/ios.meta"; then fail "legacy readability proof filled a missing backend field"; fi
assert_grep 'remote_herdr_session=fm-remote' "$HOME_DIR/state/ios.meta" "legacy relaunch lost its explicit session evidence"
pass "a pre-Rex parent relaunch uses exact existing session/target proof without filling backend metadata"

echo "ALL TESTS PASSED"
