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
ROUTE_HOME='/srv/fm-home'
mkdir -p "$HOME_DIR/data" "$HOME_DIR/state" "$HOME_DIR/config" "$REMOTE_HOME/config" \
  "$REMOTE_HOME/bin" "$REMOTE_HOME/state/parent-route"
printf 'ios\n' > "$REMOTE_HOME/.fm-secondmate-home"
: > "$REMOTE_HOME/AGENTS.md"
fm_write_meta "$REMOTE_HOME/state/parent-route/ios.meta" \
  "endpoint_task_id=ios" "kind=secondmate" "backend=herdr" \
  "home=$REMOTE_HOME" "worktree=$REMOTE_HOME" "project=$REMOTE_HOME" \
  "window=Fleet.A:w1:p1" "herdr_session=Fleet.A" \
  "herdr_workspace_id=w1" "herdr_tab_id=t1" "herdr_pane_id=w1:p1"

printf -- '- ios - iOS delivery (host: remote-mac; root: /srv/fm; home: %s; session: Fleet.A; scope: iOS; projects: alpha; added 2026-08-01)\n' "$ROUTE_HOME" \
  > "$HOME_DIR/data/secondmates.md"

reset_meta() {
  fm_write_meta "$HOME_DIR/state/ios.meta" \
    "window=remote:ios" \
    "endpoint_task_id=ios" \
    "worktree=$ROUTE_HOME" \
    "project=/srv/fm" \
    "harness=pi" \
    "kind=secondmate" \
    "mode=secondmate" \
    "yolo=off" \
    "model=openai-codex/gpt-5.6-sol" \
    "effort=medium" \
    "home=$ROUTE_HOME" \
    "projects=alpha" \
    "remote_host=remote-mac" \
    "remote_root=/srv/fm" \
    "remote_backend=herdr" \
    "remote_herdr_session=Fleet.A" \
    "remote_target=Fleet.A:w1:p1"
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
[ "$(perl -MMIME::Base64=decode_base64 -e 'print decode_base64($ARGV[0])' "$3")" = "$FM_FAKE_ROUTE_HOME" ] || exit 92
argv_b64=$4
args=()
while IFS= read -r -d '' arg; do args+=("$arg"); done < <(
  perl -MMIME::Base64=decode_base64 -e 'print decode_base64($ARGV[0])' "$argv_b64")
if [ "${args[0]}" = fm-remote-inherit.sh ]; then
  FM_HOME="$FM_FAKE_REMOTE_HOME" exec "$FM_FAKE_INHERIT" "${args[@]:1}"
fi
[ "${args[0]}" = fm-remote-secondmate-control.sh ] || exit 93
set -- "${args[@]:1}"
while :; do
  case "$1" in --herdr-session|--expected-backend|--expected-target) shift 2 ;; *) break ;; esac
done
export FM_HOME="$FM_FAKE_REMOTE_HOME"
action=$1 id=$2 harness=${3:-} model=${4:-} effort=${5:-}
if [ "$action" = inherit ]; then
  if [ "$FM_FAKE_RELAUNCH_MODE" = old-peer ]; then
    if [ -n "${FM_TEST_OLD_CONTROL:-}" ]; then
      exec "$FM_TEST_OLD_CONTROL" "${args[@]:1}"
    fi
    [ "$#" -eq 7 ] || exit 2
  fi
  if [ "$FM_FAKE_RELAUNCH_MODE" = fail-push ] && [ "$harness" = put ]; then
    echo 'injected inheritance failure' >&2
    exit 1
  fi
  case "$FM_FAKE_RELAUNCH_MODE:$harness" in
    lost-70:put|lost-124:put)
      "$FM_FAKE_CONTROL" "${args[@]:1}" >/dev/null || exit $?
      exit "${FM_FAKE_RELAUNCH_MODE#lost-}"
      ;;
  esac
  exec "$FM_FAKE_CONTROL" "${args[@]:1}"
fi
[ "$id" = ios ] || exit 94
if [ "$action" = send-stdin ]; then
  : > "$FM_HOME/reread-attempted"
  [ "$FM_FAKE_RELAUNCH_MODE" != fail-send ] || exit 1
  exit 0
fi
[ "$action" = relaunch ] || exit 94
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
session=Fleet.A target=Fleet.A:w1:p1
if [ "$FM_FAKE_RELAUNCH_MODE" = old-peer ]; then
  session=fm-remote target=fm-remote:w1:p2
fi
printf 'relaunched %s harness=%s from=pi model=%s effort=%s backend=herdr endpoint=%s worktree=/srv/fm-home\n' \
  "$id" "$harness" "$model" "$effort" "$target"
printf 'schema=fm-remote-secondmate-control.v1\n'
printf 'backend=herdr\n'
printf 'target=%s\n' "$target"
printf 'herdr_session=%s\n' "$session"
printf 'harness=%s\n' "$harness"
printf 'model=%s\n' "$model"
printf 'effort=%s\n' "$effort"
SH
chmod +x "$FAKEBIN/fake-ssh"

run_command() {
  local command=$1; shift
  env HOME="$TMP" FM_HOME="$HOME_DIR" FM_SSH_BIN="$FAKEBIN/fake-ssh" \
    FM_FAKE_ROUTE_HOME="$ROUTE_HOME" \
    FM_FAKE_RELAUNCH_MODE="${FM_FAKE_RELAUNCH_MODE:-}" \
    FM_FAKE_CONTROL="$ROOT/bin/fm-remote-secondmate-control.sh" \
    FM_FAKE_INHERIT="$ROOT/bin/fm-remote-inherit.sh" \
    FM_FAKE_REMOTE_HOME="$REMOTE_HOME" \
    FM_INHERITABLE_CONFIG=codex-approval-mode FM_SEND_SETTLE=0 \
    "$ROOT/bin/$command" "$@" 2>&1
}

run_relaunch() {
  run_command fm-remote-secondmate-relaunch.sh "$@"
}

# --- relaunch sees inherited changes and removals, and refuses a failed push ---
reset_meta
# A sibling route cannot be contacted successfully by this fixture, and must
# not gate a relaunch of ios.
printf -- '- sibling - Other delivery (host: sibling-mac; root: /srv/fm; home: /srv/sibling; scope: other; projects: alpha; added 2026-08-01)\n' \
  >> "$HOME_DIR/data/secondmates.md"
awk '{gsub(/ios/, "sibling"); gsub(/remote-mac/, "sibling-mac"); gsub(/fm-home/, "sibling"); print}' \
  "$HOME_DIR/state/ios.meta" > "$HOME_DIR/state/sibling.meta"
printf 'bypass\n' > "$TMP/prior-approval"
PRIOR_HASH=$(shasum -a 256 "$TMP/prior-approval" | awk '{print $1}')
FM_HOME="$REMOTE_HOME" FM_INHERITABLE_CONFIG=codex-approval-mode \
  "$ROOT/bin/fm-remote-secondmate-control.sh" --herdr-session Fleet.A \
  inherit ios put config/codex-approval-mode 7 "$PRIOR_HASH" 40 < "$TMP/prior-approval" \
  || fail 'cannot establish receiver generation 40'
printf 'approve-for-me\n' > "$HOME_DIR/config/codex-approval-mode"
OUT=$(FM_REMOTE_INHERIT_PUSH_JOBS=00 FM_FAKE_RELAUNCH_MODE=fail-send run_relaunch ios codex - -); RC=$?
expect_code 0 "$RC" "relaunch must recover the sender counter and transfer with a zero-padded job count"$'\n'"$OUT"
grep -Fxq 'approve-for-me' "$REMOTE_HOME/approval-at-relaunch" \
  || fail "the changed approval mode was not in place at relaunch"
assert_absent "$REMOTE_HOME/reread-attempted" "relaunch must not deliver a reread to the outgoing agent"
pass "a remote relaunch sees the changed inherited approval mode"

rm -f "$HOME_DIR/state/sibling.meta"
OUT=$(FM_FAKE_RELAUNCH_MODE=fail-send run_command fm-config-push.sh); RC=$?
expect_code 0 "$RC" "an unchanged fleet push must not nudge a confirmed replacement"$'\n'"$OUT"
assert_absent "$REMOTE_HOME/reread-attempted" "a confirmed relaunch left a redundant reread"

printf 'bypass\n' > "$HOME_DIR/config/codex-approval-mode"
OUT=$(FM_FAKE_RELAUNCH_MODE=refuse run_relaunch ios codex - -); RC=$?
expect_code 1 "$RC" "the fixture must refuse relaunch after applying the new config"$'\n'"$OUT"
assert_contains "$OUT" 'unverified remote secondmate harness' 'the refusal must come from the host relaunch'
grep -Fxq bypass "$REMOTE_HOME/config/codex-approval-mode" || fail 'the refused relaunch did not transfer the change'
OUT=$(FM_FAKE_RELAUNCH_MODE=fail-send run_command fm-config-push.sh); RC=$?
expect_code 1 "$RC" "fleet push must still report failed reread delivery"$'\n'"$OUT"
assert_present "$REMOTE_HOME/reread-attempted" "fleet push did not try the owed reread"
assert_contains "$OUT" 'config-reread: send failed; retry retained' "failed fleet delivery must remain owed"
OUT=$(run_command fm-config-push.sh); RC=$?
expect_code 0 "$RC" "fleet push should deliver the retained reread"$'\n'"$OUT"
assert_contains "$OUT" 'config-reread: sent' "an unchanged fleet push should retry the owed reread"
OUT=$(run_command fm-config-push.sh --remote ios); RC=$?
expect_code 2 "$RC" "fleet push must not expose a targeted mode"
pass "fleet push keeps and retries the reread obligation"

for lost_status in 70 124; do
  printf 'approve-for-me\n' > "$HOME_DIR/config/codex-approval-mode"
  printf 'bypass\n' > "$REMOTE_HOME/config/codex-approval-mode"
  rm -f "$REMOTE_HOME/approval-at-relaunch" "$REMOTE_HOME/reread-attempted"
  OUT=$(FM_FAKE_RELAUNCH_MODE="lost-$lost_status" run_relaunch ios codex - -); RC=$?
  expect_code 4 "$RC" "a lost transfer result must gate relaunch: $OUT"
  assert_absent "$REMOTE_HOME/approval-at-relaunch" 'a lost result allowed host relaunch'
  grep -Fxq 'approve-for-me' "$REMOTE_HOME/config/codex-approval-mode" || fail 'fixture did not commit the transfer before losing the result'
  OUT=$(run_command fm-config-push.sh); RC=$?
  expect_code 0 "$RC" "fleet push must retry a reread after a lost transfer result: $OUT"
  assert_present "$REMOTE_HOME/reread-attempted" 'an unconfirmed transfer lost its reread obligation'
done
pass 'lost transfer results leave a reread owed to the old agent'

cp "$HOME_DIR/data/secondmates.md" "$TMP/custom-registry"
sed 's/session: Fleet[.]A; //' "$TMP/custom-registry" > "$HOME_DIR/data/secondmates.md"
cp "$HOME_DIR/state/ios.meta" "$TMP/custom-parent"
sed 's/Fleet[.]A/fm-remote/g' "$TMP/custom-parent" > "$HOME_DIR/state/ios.meta"
cp "$REMOTE_HOME/state/parent-route/ios.meta" "$TMP/custom-endpoint"
sed -e 's/Fleet[.]A/fm-remote/g' -e 's/w1:p1/w1:p2/g' "$TMP/custom-endpoint" \
  > "$REMOTE_HOME/state/parent-route/ios.meta"
printf 'different-mate\n' > "$REMOTE_HOME/.fm-secondmate-home"
sed -e 's/endpoint_task_id=ios/endpoint_task_id=different-mate/' -e 's/Fleet[.]A/fm-remote/g' \
  "$REMOTE_HOME/state/parent-route/ios.meta" > "$REMOTE_HOME/state/parent-route/different-mate.meta"
printf 'bypass\n' > "$REMOTE_HOME/config/codex-approval-mode"
OUT=$(run_relaunch ios codex - -); RC=$?
expect_code 4 "$RC" "relaunch must refuse a reassigned legacy home: $OUT"
assert_contains "$OUT" 'remote home belongs to different-mate, not ios' 'legacy relaunch writes must bind the requested mate'
grep -Fxq bypass "$REMOTE_HOME/config/codex-approval-mode" || fail "relaunch changed another mate's config"
printf 'ios\n' > "$REMOTE_HOME/.fm-secondmate-home"
pass 'legacy relaunch refuses a reassigned home before writing'

printf '1\n' > "$HOME_DIR/state/.remote-inherit-ios.generation"
OUT=$(FM_FAKE_RELAUNCH_MODE=old-peer run_relaunch ios codex - -); RC=$?
expect_code 0 "$RC" "older legacy receiver must recover its generation without the old pane: $OUT"
grep -Fxq 'approve-for-me' "$REMOTE_HOME/approval-at-relaunch" || fail 'legacy relaunch did not apply config at the recovered generation'
assert_grep 'remote_target=fm-remote:w1:p2' "$HOME_DIR/state/ios.meta" 'relaunch did not publish the confirmed pane'
cp "$TMP/custom-registry" "$HOME_DIR/data/secondmates.md"
cp "$TMP/custom-parent" "$HOME_DIR/state/ios.meta"
cp "$TMP/custom-endpoint" "$REMOTE_HOME/state/parent-route/ios.meta"
pass 'older legacy receiver recovers generation with a changed pane'

rm -f "$HOME_DIR/config/codex-approval-mode" "$REMOTE_HOME/approval-at-relaunch"
OUT=$(run_relaunch ios codex - -); RC=$?
expect_code 0 "$RC" "a remote relaunch with an inherited removal should succeed"$'\n'"$OUT"
grep -Fxq 'absent' "$REMOTE_HOME/approval-at-relaunch" \
  || fail "the removed approval mode was still in place at relaunch"
pass "a remote relaunch sees removal of the inherited approval mode"

rm -f "$REMOTE_HOME/approval-at-relaunch"
printf 'approve-for-me\n' > "$HOME_DIR/config/codex-approval-mode"
cp "$HOME_DIR/state/ios.meta" "$TMP/ios-before-push-failure.meta"
OUT=$(FM_FAKE_RELAUNCH_MODE=fail-push run_relaunch ios claude - -); RC=$?
[ "$RC" -ne 0 ] || fail "a failed config push must refuse the relaunch"
assert_contains "$OUT" 'inherited config push failed for ios; relaunch not attempted' \
  "the failure should explain why the mate did not relaunch"
assert_contains "$OUT" 'injected inheritance failure' "the push failure reason should reach the caller"
assert_absent "$REMOTE_HOME/approval-at-relaunch" "a failed config push reached the host relaunch"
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
assert_grep 'remote_herdr_session=Fleet.A' "$HOME_DIR/state/ios.meta" "legacy relaunch lost its explicit session evidence"
pass "a pre-Rex parent relaunch uses exact existing session/target proof without filling backend metadata"

echo "ALL TESTS PASSED"
