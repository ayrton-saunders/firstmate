#!/usr/bin/env bash
# Tests for bin/fm-update.sh: fast-forward-only self-update of a running
# firstmate repo and every registered secondmate home.
#
# The guarantees under test mirror fm-fleet-sync.sh and prime directive #3:
#   - The running firstmate repo (on its default branch) fast-forwards from
#     origin; a leased secondmate home (detached HEAD on the default branch)
#     fast-forwards the same way.
#   - A dirty, offline, wrong-branch, or genuinely unique diverged target is
#     skipped and reported, never forced or stashed, so unlanded work survives.
#     Divergence leaves a durable reconciliation record, while a clean local
#     result already present upstream after a squash merge heals automatically.
#   - The update is a single-parent fast-forward (never a merge commit) and a
#     fast-forward of one worktree never disturbs another worktree's checkout
#     or the shared default branch.
#   - The caller-action summary is correct: reread-firstmate flips to yes only
#     when the instruction surface (AGENTS.md / bin / .agents/skills) changed, and
#     the two secondmate action sets are disjoint and correctly gated -
#     restart-secondmates carries EVERY live mate this pass left on origin's tip
#     whose recorded runtime can prove a restart, INCLUDING one that was already
#     there and one whose advance touched no instruction surface, because a
#     restart is also what re-resolves launch-time harness wiring; a live mate
#     whose runtime cannot prove a restart falls to nudge-secondmates; and a mate
#     whose home was skipped or whose endpoint is stopped gets no action at all.
#   - Secondmate homes resolve from both state/<id>.meta and the
#     data/secondmates.md registry, deduped, and the firstmate repo is never
#     re-processed as one of its own secondmates.
#   - An optional config/self-update-source moves the primary to that one remote
#     branch instead of origin, under the same fast-forward guards, and local
#     secondmates (linked worktree or standalone clone) follow the primary's
#     resulting commit; an unusable file refuses the whole update before
#     anything moves rather than falling back to origin.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

UPDATE="$ROOT/bin/fm-update.sh"

# Deterministic, isolated git identity for fixture commits.
fm_git_identity fmtest fmtest@example.com

TMP_ROOT=$(fm_test_tmproot fm-update-tests)

# Build a fresh world: a bare origin seeded with one commit, a firstmate repo
# clone checked out on main, and a home dir with state/ and data/. Echoes the
# world dir. Files seeded: AGENTS.md, README.md, bin/tool.sh, and an internal skill note.
new_world() {
  local name=$1 w
  w="$TMP_ROOT/$name"
  mkdir -p "$w/home/state" "$w/home/data" "$w/fakebin" "$w/fake"
  : > "$w/fake/windows"
  cat > "$w/fakebin/tmux" <<'SH'
#!/usr/bin/env bash
set -u
case "${1:-}" in
  list-windows) cat "$FM_FAKE_DIR/windows" ;;
  display-message)
    target=
    for arg in "$@"; do
      case "$arg" in main:fm-*) target=$arg ;; esac
    done
    case "${*: -1}" in
      *pane_current_command*)
        id=${target##*fm-}
        if [ -e "$FM_FAKE_DIR/dead-$id" ]; then printf 'zsh\n'; else printf 'claude\n'; fi
        ;;
      *) printf '\n' ;;
    esac
    ;;
esac
SH
  chmod +x "$w/fakebin/tmux"
  # Fresh watcher beacon keeps fm-guard quiet.
  touch "$w/home/state/.last-watcher-beat"

  git init -q --bare "$w/origin.git"
  git -C "$w/origin.git" symbolic-ref HEAD refs/heads/main
  git clone -q "$w/origin.git" "$w/seed" 2>/dev/null

  printf 'v1\n' > "$w/seed/AGENTS.md"
  printf 'r1\n' > "$w/seed/README.md"
  mkdir -p "$w/seed/bin" "$w/seed/.agents/skills"
  printf 'echo a\n' > "$w/seed/bin/tool.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$w/seed/bin/fm-remote-secondmate-control.sh"
  chmod +x "$w/seed/bin/fm-remote-secondmate-control.sh"
  printf 's1\n' > "$w/seed/.agents/skills/note.md"
  git -C "$w/seed" add -A
  git -C "$w/seed" commit -qm c1
  git -C "$w/seed" push -q origin main

  git clone -q "$w/origin.git" "$w/main"
  git -C "$w/main" remote set-head origin main >/dev/null 2>&1 || true

  printf '%s\n' "$w"
}

# Add a secondmate home as a DETACHED worktree of the firstmate repo (matching
# how treehouse leases a secondmate home), plus its state meta. Args: world id.
# The recorded runtime matters to the action split, so it is part of the fixture:
# harness defaults to a control-verified adapter on the default (tmux) backend,
# which is what makes a restart provable. Pass a backend to model one that cannot
# prove an agent stopped.
add_sm() {
  local w=$1 id=$2 harness=${3:-claude} backend=${4:-}
  git -C "$w/main" worktree add -q --detach "$w/$id" main
  {
    printf 'window=main:fm-%s\n' "$id"
    printf 'endpoint_task_id=%s\n' "$id"
    printf 'worktree=%s/%s\n' "$w" "$id"
    printf 'project=%s/%s\n' "$w" "$id"
    printf 'kind=secondmate\n'
    printf 'harness=%s\n' "$harness"
    [ -z "$backend" ] || printf 'backend=%s\n' "$backend"
    printf 'home=%s/%s\n' "$w" "$id"
  } > "$w/home/state/$id.meta"
  printf 'fm-%s\n' "$id" >> "$w/fake/windows"
  printf '%s\n' "$id" > "$w/$id/.fm-secondmate-home"
}

# Advance origin by one commit. mode=instr changes the whole instruction surface
# (AGENTS.md, bin, .agents/skills) plus README; mode=bin changes only bin/, which
# a running agent re-executes rather than holding; mode=readme changes only README.
bump_origin() {
  local w=$1 mode=$2
  git -C "$w/seed" pull -q origin main >/dev/null 2>&1 || true
  printf 'r-%s\n' "$mode" >> "$w/seed/README.md"
  if [ "$mode" = instr ]; then
    printf 'v2\n' > "$w/seed/AGENTS.md"
    printf 'echo b\n' > "$w/seed/bin/tool.sh"
    printf 's2\n' > "$w/seed/.agents/skills/note.md"
  fi
  if [ "$mode" = bin ]; then
    printf 'echo b-%s\n' "$RANDOM" > "$w/seed/bin/tool.sh"
  fi
  git -C "$w/seed" add -A
  git -C "$w/seed" commit -qm "bump-$mode"
  git -C "$w/seed" push -q origin main
}

run_update() {
  local w=$1; shift
  PATH="$w/fakebin:$PATH" FM_FAKE_DIR="$w/fake" \
    FM_SSH_BIN="${FM_TEST_SSH_BIN:-ssh}" \
    FM_STATE_OVERRIDE="$w/home/state" FM_DATA_OVERRIDE="$w/home/data" \
    FM_CONFIG_OVERRIDE="$w/home/config" FM_PROJECTS_OVERRIDE="$w/home/projects" \
    FM_ROOT_OVERRIDE="$w/main" FM_HOME="$w/home" "$UPDATE" "$@" 2>"${FM_TEST_UPDATE_STDERR:-/dev/null}"
}

# --- T1: main + secondmate behind, instruction change; FF, not a merge ------
# Combines the former T1 (fast-forward + reread + nudge signalling) and T2
# (the advance is a single-parent fast-forward, never a merge commit) into one
# world so both contracts are proven against the same update run.
test_updates_main_and_secondmate() {
  local w out
  w=$(new_world t1)
  add_sm "$w" sm1
  bump_origin "$w" instr

  out=$(run_update "$w")

  assert_contains "$out" "firstmate: updated " "firstmate fast-forwarded"
  assert_contains "$out" "secondmate sm1: updated " "secondmate fast-forwarded"
  assert_contains "$out" "reread-firstmate: yes" "instruction change triggers reread"
  assert_contains "$out" "restart-secondmates: fm-sm1" "a changed AGENTS.md must move the secondmate into the restart set"
  assert_contains "$out" "nudge-secondmates: none" "a restarted secondmate must not also be nudged"

  # Fast-forward landed: HEAD == origin/main on both targets.
  [ "$(git -C "$w/main" rev-parse HEAD)" = "$(git -C "$w/main" rev-parse origin/main)" ] \
    || fail "firstmate HEAD not at origin/main"
  [ "$(git -C "$w/sm1" rev-parse HEAD)" = "$(git -C "$w/sm1" rev-parse origin/main)" ] \
    || fail "secondmate HEAD not at origin/main"
  # Firstmate stays on its default branch; secondmate stays detached.
  [ "$(git -C "$w/main" symbolic-ref --short HEAD 2>/dev/null)" = "main" ] \
    || fail "firstmate left its default branch"
  git -C "$w/sm1" symbolic-ref -q HEAD >/dev/null \
    && fail "secondmate worktree is no longer detached"
  # A fast-forwarded tip has exactly one parent; a merge commit would have two.
  [ "$(git -C "$w/main" rev-list --parents -n1 HEAD | wc -w | tr -d ' ')" -eq 2 ] \
    || fail "firstmate tip is not a single-parent fast-forward"
  [ "$(git -C "$w/sm1" rev-list --parents -n1 HEAD | wc -w | tr -d ' ')" -eq 2 ] \
    || fail "secondmate tip is not a single-parent fast-forward"
  pass "T1 main + secondmate fast-forward (single-parent), reread + restart signalled"
}

# --- T3: README-only change does not trigger a reread ----------------------
test_reread_gate_is_instruction_only() {
  local w out
  w=$(new_world t3)
  add_sm "$w" sm1
  bump_origin "$w" readme

  out=$(run_update "$w")

  assert_contains "$out" "firstmate: updated " "firstmate still advanced"
  assert_contains "$out" "reread-firstmate: no" "non-instruction change skips reread"
  # The running firstmate reads nothing new, but the mate's agent still holds its
  # launch-time wiring from before the pass, which only a restart re-resolves.
  assert_contains "$out" "restart-secondmates: fm-sm1" \
    "a live mate on the new tip must restart even when no instruction file moved"
  assert_contains "$out" "nudge-secondmates: none" "a restarted secondmate must not also be nudged"
  pass "T3 a non-instruction advance still restarts the live secondmate"
}

# --- T3b: a bin/-only advance restarts too ---------------------------------
# Helpers under bin/ do reload themselves on the next call, but the mate's agent
# still froze its launch-time harness wiring before this pass, so the restart is
# not redundant and the old bin/-only carve-out no longer applies.
test_bin_only_advance_restarts() {
  local w out
  w=$(new_world t3b)
  add_sm "$w" sm1
  bump_origin "$w" bin

  out=$(run_update "$w")

  assert_contains "$out" "reread-firstmate: yes" "a bin/ change is still an instruction-surface advance"
  assert_contains "$out" "restart-secondmates: fm-sm1" "a bin/-only advance must still restart the live mate"
  assert_contains "$out" "nudge-secondmates: none" "a restarted secondmate must not also be nudged"
  pass "T3b a bin/-only advance restarts the secondmate"
}

# --- T3c: an unverifiable runtime receives the fallback nudge ----------------
test_unprovable_runtime_gets_fallback_nudge() {
  local w out
  w=$(new_world t3c)
  # zellij has no recovery-grade agent-state classifier, so no restart there can
  # ever prove the old agent stopped and the replacement came up.
  add_sm "$w" sm1 claude zellij
  bump_origin "$w" instr

  out=$(run_update "$w")

  assert_contains "$out" "restart-secondmates: none" "an unprovable runtime must stay out of the restart set"
  assert_contains "$out" "nudge-secondmates: fm-sm1" "an unverifiable runtime must retain the fallback re-read nudge"
  pass "T3c an unverifiable secondmate receives the fallback nudge"
}

# --- T3d: an already-stopped mate is left to startup recovery ---------------
test_dead_secondmate_gets_no_action() {
  local w out
  w=$(new_world t3d)
  add_sm "$w" sm1
  : > "$w/fake/dead-sm1"
  bump_origin "$w" instr

  out=$(run_update "$w")

  assert_contains "$out" "secondmate sm1: updated " "the stopped mate's safe checkout still advances"
  assert_contains "$out" "restart-secondmates: none" "a stopped mate must not be sent to restart"
  assert_contains "$out" "nudge-secondmates: none" "a stopped mate must not receive a queued nudge"
  pass "T3d an already-stopped secondmate is left to startup recovery"
}

# --- T3e: a legacy remote advance still restarts ---------------------------
# The host's instr= suffix is reporting detail; the parent no longer routes on it,
# so an older host that cannot report a diff can no longer suppress the restart.
test_legacy_remote_advance_restarts() {
  local w out fake_ssh
  w=$(new_world t3e)
  fake_ssh="$w/fakebin/fake-ssh"
  cat > "$fake_ssh" <<'SH'
#!/usr/bin/env bash
set -u
cat > /dev/null
while [ "$#" -gt 0 ]; do
  case "$1" in -o) shift 2 ;; --) shift; break ;; *) exit 90 ;; esac
done
shift 2
argv_b64=$4
decode() { printf '%s' "$1" | base64 --decode 2>/dev/null || printf '%s' "$1" | base64 -D; }
rargs=()
while IFS= read -r -d '' a; do rargs+=("$a"); done < <(decode "$argv_b64")
while :; do
  case "${rargs[1]:-}" in
    --herdr-session|--expected-backend|--expected-target|--route-id) rargs=("${rargs[0]}" "${rargs[@]:3}") ;;
    *) break ;;
  esac
done
case "${rargs[1]:-}" in
  update)
    [ "${FM_TEST_REMOTE_UPDATE_FAIL_SECOND:-0}:${rargs[2]:-}" != 1:sm2 ] || exit 1
    printf 'synced: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n'
    ;;
  state) printf 'alive\n' ;;
  *) exit 91 ;;
esac
SH
  chmod +x "$fake_ssh"
  cat > "$w/home/state/sm1.meta" <<EOF
window=remote:sm1
endpoint_task_id=sm1
worktree=/srv/sm1
project=/srv/sm1
harness=claude
kind=secondmate
home=/srv/sm1
remote_host=remote-mac
remote_root=/srv/fm
remote_backend=herdr
remote_herdr_session=fm-remote
remote_target=fm-remote:p1
EOF
  printf -- '- sm1 - remote domain (host: remote-mac; root: /srv/fm; home: /srv/sm1; scope: things; projects: p; added 2026-09-03)\n' \
    > "$w/home/data/secondmates.md"

  sed 's/sm1/sm2/g; s/fm-remote/fm-two/g' "$w/home/state/sm1.meta" > "$w/home/state/sm2.meta"
  printf -- '- sm2 - second remote domain (host: remote-mac; root: /srv/fm; home: /srv/sm2; session: fm-two; scope: things; projects: p; added 2026-09-03)\n' >> "$w/home/data/secondmates.md"
  out=$(FM_TEST_SSH_BIN="$fake_ssh" run_update "$w")

  assert_contains "$out" "remote secondmate sm2: updated on remote-mac" "a shared host suppressed the second home update"
  assert_contains "$out" "restart-secondmates: fm-sm1 fm-sm2" "a shared code root suppressed per-home restart verification"
  assert_contains "$out" "remote secondmate sm1: updated on remote-mac" \
    "the legacy remote advance was not accepted"
  assert_contains "$out" "restart-secondmates: fm-sm1" \
    "a live remote mate on the new tip must restart even when the host reports no instruction diff"
  assert_contains "$out" "nudge-secondmates: none" \
    "a restarted remote mate must not also be steered"
  cp "$w/home/state/sm1.meta" "$w/sm1.before"
  cp "$w/home/state/sm2.meta" "$w/sm2.before"
  out=$(FM_TEST_UPDATE_STDERR="$w/partial.err" FM_TEST_REMOTE_UPDATE_FAIL_SECOND=1 FM_TEST_SSH_BIN="$fake_ssh" run_update "$w")
  assert_contains "$(cat "$w/partial.err")" 'remote secondmate sm2: skipped on remote-mac:' "one-home update failure was hidden"
  assert_contains "$out" 'restart-secondmates: fm-sm1' "successful sibling lost its restart result"
  assert_not_contains "$out" 'restart-secondmates: fm-sm1 fm-sm2' "failed home was scheduled for restart"
  cmp -s "$w/home/state/sm1.meta" "$w/sm1.before" || fail "partial update changed first endpoint evidence"
  cmp -s "$w/home/state/sm2.meta" "$w/sm2.before" || fail "partial update changed second endpoint evidence"
  pass "T3e legacy and custom homes on one host retain separate update and restart results, including partial failure"
}

# --- T4: dirty secondmate is skipped, its edit preserved -------------------
test_dirty_secondmate_skipped() {
  local w out
  w=$(new_world t4)
  add_sm "$w" sm1
  bump_origin "$w" instr
  printf 'uncommitted local edit\n' >> "$w/sm1/AGENTS.md"

  out=$(run_update "$w")

  assert_contains "$out" "secondmate sm1: skipped: dirty working tree" "dirty home skipped"
  assert_not_contains "$out" "fm-sm1" "skipped secondmate is not nudged"
  grep -q 'uncommitted local edit' "$w/sm1/AGENTS.md" \
    || fail "dirty edit was discarded"
  pass "T4 dirty secondmate skipped, local edit preserved"
}

# --- T5: diverged secondmate is skipped, its commit preserved --------------
test_diverged_secondmate_skipped() {
  local w out before marker second_out
  w=$(new_world t5)
  add_sm "$w" sm1
  # Local commit on the secondmate's detached HEAD makes it diverge from origin.
  printf 'fork work\n' > "$w/sm1/AGENTS.md"
  git -C "$w/sm1" add -A
  git -C "$w/sm1" commit -qm local-work
  before=$(git -C "$w/sm1" rev-parse HEAD)
  bump_origin "$w" instr

  out=$(run_update "$w")

  assert_contains "$out" "secondmate sm1: skipped: diverged from origin/main" "diverged home skipped"
  assert_contains "$out" "reconciliation required (record:" "diverged skip is actionable"
  assert_not_contains "$out" "fm-sm1" "diverged secondmate is not nudged"
  [ "$(git -C "$w/sm1" rev-parse HEAD)" = "$before" ] \
    || fail "diverged secondmate HEAD moved (unlanded work at risk)"
  marker="$w/home/state/.secondmate-update-reconcile/sm1.pending"
  assert_present "$marker" "diverged secondmate did not retain a durable reconciliation record"
  assert_grep 'schema=fm-secondmate-update-reconcile.v1' "$marker" "divergence record schema missing"
  assert_grep "local_commit=$before" "$marker" "divergence record lost the protected local commit"

  second_out=$(run_update "$w")
  assert_contains "$second_out" "reconciliation required (record: $marker)" \
    "a later update did not surface the durable divergence"
  pass "T5 diverged secondmate is preserved and durably actionable"
}

test_squash_merged_divergence_reconciles() {
  local w branch_base local_tip out marker
  w=$(new_world t5b)
  add_sm "$w" sm1
  branch_base=$(git -C "$w/sm1" rev-parse HEAD)

  printf 'v2\n' > "$w/sm1/AGENTS.md"
  git -C "$w/sm1" add AGENTS.md
  git -C "$w/sm1" commit -qm local-instructions
  printf 'echo squash-landed\n' > "$w/sm1/bin/tool.sh"
  git -C "$w/sm1" add bin/tool.sh
  git -C "$w/sm1" commit -qm local-tooling
  local_tip=$(git -C "$w/sm1" rev-parse HEAD)

  bump_origin "$w" readme
  out=$(run_update "$w")
  marker="$w/home/state/.secondmate-update-reconcile/sm1.pending"
  assert_contains "$out" "secondmate sm1: skipped: diverged from origin/main" \
    "unique local work was not initially protected"
  assert_present "$marker" "initial divergence did not leave its durable record"

  git -C "$w/sm1" diff "$branch_base" "$local_tip" | git -C "$w/seed" apply
  git -C "$w/seed" add -A
  git -C "$w/seed" commit -qm squash-local-contribution
  git -C "$w/seed" push -q origin main

  out=$(run_update "$w")

  assert_contains "$out" "secondmate sm1: reconciled redundant divergence" \
    "the squash-merged local result did not heal"
  [ "$(git -C "$w/sm1" rev-parse HEAD)" = "$(git -C "$w/sm1" rev-parse origin/main)" ] \
    || fail "reconciled secondmate did not reach origin/main"
  assert_absent "$marker" "successful reconciliation left the divergence marker behind"
  assert_contains "$out" "restart-secondmates: fm-sm1" \
    "the reconciled live secondmate was excluded from restart"
  pass "T5b squash-merged divergence heals and rejoins live convergence"
}

# --- T6: the git side is idempotent; the restart set is not -----------------
# This is the SSHHIP case: that mate's home was already at the target commit, so
# the old classifier skipped it entirely and its agent kept running the launch-time
# wiring it started with. An already-current live mate must still be restarted.
test_already_current_secondmate_still_restarts() {
  local w out restart_line
  w=$(new_world t6)
  add_sm "$w" sm1
  bump_origin "$w" instr
  run_update "$w" >/dev/null   # first run advances both

  out=$(run_update "$w")       # second run: nothing left to fast-forward

  assert_contains "$out" "firstmate: already current" "firstmate already current"
  assert_contains "$out" "secondmate sm1: already current" "secondmate already current"
  assert_contains "$out" "reread-firstmate: no" "no reread when nothing changed"
  restart_line=$(printf '%s\n' "$out" | grep '^restart-secondmates:')
  assert_contains "$restart_line" "fm-sm1" \
    "an already-current live secondmate must still be in the restart set"
  assert_contains "$out" "nudge-secondmates: none" "a restarted secondmate must not also be nudged"
  pass "T6 an already-current live secondmate is still restarted"
}

# --- T6b: an already-current mate that cannot be restarted stays honest -----
# Unconditional restart must not become an unconditional CLAIM of one.
test_already_current_unprovable_mate_is_nudged() {
  local w out restart_line nudge_line
  w=$(new_world t6b)
  add_sm "$w" sm1 claude zellij
  bump_origin "$w" instr
  run_update "$w" >/dev/null   # first run advances both

  out=$(run_update "$w")       # second run: the home is already on the tip

  assert_contains "$out" "secondmate sm1: already current" "the mate must need no advance"
  restart_line=$(printf '%s\n' "$out" | grep '^restart-secondmates:')
  nudge_line=$(printf '%s\n' "$out" | grep '^nudge-secondmates:')
  assert_not_contains "$restart_line" "sm1" "an unprovable runtime must stay out of the restart set"
  assert_contains "$nudge_line" "fm-sm1" "an unprovable runtime must keep the honest re-read steer"
  pass "T6b an already-current mate with an unprovable runtime is steered, not claimed as reloaded"
}

# --- T7: registry backstop + dedup + self-exclusion, one world -------------
# One world carries every secondmate-resolution edge at once:
#   reg1 - registered in secondmates.md only, NO live meta (registry backstop);
#   sm1  - present in BOTH meta and the registry (must be processed exactly once);
#   selfish - a bogus registry line pointing the firstmate repo at itself.
# Asserts: reg1 advances but is NOT nudged (no live metadata); sm1 advances,
# is processed once, and IS nudged; the firstmate repo is never re-processed.
test_registry_backstop_dedup_and_self_exclusion() {
  local w out count
  w=$(new_world t7)
  add_sm "$w" sm1
  git -C "$w/main" worktree add -q --detach "$w/reg1" main
  printf 'reg1\n' > "$w/reg1/.fm-secondmate-home"
  {
    printf -- '- reg1 - domain supervisor (home: %s/reg1; scope: things; projects: p; added 2026-06-23)\n' "$w"
    printf -- '- sm1 - dup (home: %s/sm1; scope: x; projects: p; added 2026-06-23)\n' "$w"
    printf -- '- selfish - self (home: %s/main; scope: x; projects: p; added 2026-06-23)\n' "$w"
  } > "$w/home/data/secondmates.md"
  bump_origin "$w" instr

  out=$(run_update "$w")

  assert_contains "$out" "secondmate reg1: updated " "registry-only secondmate fast-forwarded"
  assert_contains "$out" "secondmate sm1: updated " "meta+registry secondmate fast-forwarded"
  count=$(printf '%s\n' "$out" | grep -c '^secondmate sm1:' || true)
  [ "$count" -eq 1 ] || fail "secondmate sm1 processed $count times, expected 1 (dedup across meta+registry)"
  assert_not_contains "$out" "secondmate selfish" "firstmate repo re-processed as its own secondmate"
  # sm1 has live metadata, so it is nudged; reg1 has none, so it is not. Pin the
  # nudge line exactly and confirm reg1 is absent from it (not from the whole
  # output, where 'secondmate reg1: updated' legitimately appears).
  local nudge_line
  nudge_line=$(printf '%s\n' "$out" | grep '^nudge-secondmates:')
  local restart_line
  restart_line=$(printf '%s\n' "$out" | grep '^restart-secondmates:')
  assert_contains "$restart_line" "fm-sm1" "live-meta secondmate is restarted"
  assert_not_contains "$restart_line" "reg1" "registry-only secondmate without live metadata gets no action"
  assert_not_contains "$nudge_line" "sm1" "a restarted secondmate must not also be nudged"
  assert_not_contains "$nudge_line" "reg1" "registry-only secondmate without live metadata is not nudged"
  pass "T7 registry backstop resolves, dedups meta+registry, excludes the firstmate repo"
}

# --- T9: firstmate repo on a feature branch is skipped ---------------------
test_firstmate_wrong_branch_skipped() {
  local w out before
  w=$(new_world t9)
  bump_origin "$w" instr
  # Simulate firstmate mid-shipping its own change: not on the default branch.
  git -C "$w/main" checkout -q -b feature/wip
  before=$(git -C "$w/main" rev-parse HEAD)

  out=$(run_update "$w")

  assert_contains "$out" "firstmate: skipped: on feature/wip, expected main" "off-default firstmate skipped"
  assert_contains "$out" "reread-firstmate: no" "no reread when firstmate was skipped"
  [ "$(git -C "$w/main" rev-parse HEAD)" = "$before" ] \
    || fail "skipped firstmate HEAD moved"
  pass "T9 firstmate off its default branch is skipped, not forced"
}

test_firstmate_detached_head_skipped() {
  local w out before
  w=$(new_world t10)
  bump_origin "$w" instr
  git -C "$w/main" checkout -q --detach HEAD
  before=$(git -C "$w/main" rev-parse HEAD)

  out=$(run_update "$w")

  assert_contains "$out" "firstmate: skipped: detached HEAD, expected main" "detached firstmate skipped"
  assert_contains "$out" "reread-firstmate: no" "no reread when detached firstmate was skipped"
  [ "$(git -C "$w/main" rev-parse HEAD)" = "$before" ] \
    || fail "detached firstmate HEAD moved"
  pass "T10 firstmate detached HEAD is skipped"
}

test_unsafe_secondmate_home_skipped_before_git_update() {
  local w out bad before
  w=$(new_world t11)
  bad="$w/home/projects/bad"
  mkdir -p "$w/home/projects"
  git clone -q "$w/origin.git" "$bad"
  printf 'bad\n' > "$bad/.fm-secondmate-home"
  before=$(git -C "$bad" rev-parse HEAD)
  printf -- '- bad - bad home (home: %s; scope: x; projects: p; added 2026-06-23)\n' \
    "$bad" > "$w/home/data/secondmates.md"
  bump_origin "$w" instr

  out=$(run_update "$w")

  assert_contains "$out" "secondmate bad: skipped: unsafe home: secondmate home cannot be inside the active firstmate home" \
    "unsafe project-like home skipped"
  assert_contains "$out" "nudge-secondmates: none" "unsafe home is not nudged"
  [ "$(git -C "$bad" rev-parse HEAD)" = "$before" ] \
    || fail "unsafe secondmate home HEAD moved"
  pass "T11 unsafe secondmate home is not fast-forwarded"
}

# --- T12: a self-update rebinds a locally armed watch on the primary --------
# A self-update fast-forwards bin/ in place, changing bytes an armed
# fm-procevent-when watch's trust binding was hashed against with no
# tampering involved; without a rebind the very next fire would be refused.
test_primary_update_rebinds_local_watch() {
  local w before_hash after_hash out spec
  w=$(new_world t12)
  mkdir -p "$w/seed/bin"
  printf "#!/usr/bin/env bash\necho v1 >> \"\$1\"\n" > "$w/seed/bin/watched-action.sh"
  chmod +x "$w/seed/bin/watched-action.sh"
  git -C "$w/seed" add -A
  git -C "$w/seed" commit -qm add-watched-action
  git -C "$w/seed" push -q origin main
  git -C "$w/main" pull -q origin main

  FM_ROOT_OVERRIDE="$w/main" FM_HOME="$w/home" "$ROOT/bin/fm-procevent-when.sh" \
    arm rebind-primary --interval 60 --stable 1 \
    --condition true --action "$w/main/bin/watched-action.sh" "$w/rebind.log" >/dev/null
  spec="$w/home/state/when/when-rebind-primary.spec"
  before_hash=$(grep '^action_sha256=' "$spec")

  printf "#!/usr/bin/env bash\necho v2 >> \"\$1\"\n" > "$w/seed/bin/watched-action.sh"
  git -C "$w/seed" add -A
  git -C "$w/seed" commit -qm bump-watched-action
  git -C "$w/seed" push -q origin main

  out=$(run_update "$w")

  assert_contains "$out" "firstmate: updated " "the primary still advanced"
  assert_contains "$out" "rebound: when-rebind-primary" "the primary self-update rebound its own locally armed watch"
  after_hash=$(grep '^action_sha256=' "$spec")
  [ "$before_hash" != "$after_hash" ] \
    || fail "the watch's trust binding was not refreshed to match the updated action bytes"
  pass "T12 a self-update rebinds a locally armed watch on the primary"
}

# New operations run on real miniature histories; publication and lifecycle stay local.
test_pinned_consumption() {
  local w old local_before target out rc mode
  for mode in moved dirty branch detached operation shallow default malformed diverged redundant success; do
    w=$(new_world "pin-$mode")
    add_sm "$w" sm1
    old=$(git -C "$w/main" rev-parse HEAD)
    bump_origin "$w" readme
    target=$(git -C "$w/seed" rev-parse HEAD)
    case "$mode" in
      moved) target=$old ;;
      dirty) printf 'keep\n' > "$w/main/untracked" ;;
      branch) git -C "$w/main" checkout -qb feature ;;
      detached) git -C "$w/main" checkout -q --detach ;;
      operation) git -C "$w/main" rev-parse HEAD > "$(git -C "$w/main" rev-parse --absolute-git-dir)/MERGE_HEAD" ;;
      shallow) printf '%s\n' "$old" > "$(git -C "$w/main" rev-parse --absolute-git-dir)/shallow" ;;
      default)
        git -C "$w/origin.git" update-ref refs/heads/replacement "$target"
        git -C "$w/origin.git" symbolic-ref HEAD refs/heads/replacement ;;
      malformed) target=abc ;;
      diverged|redundant)
        if [ "$mode" = redundant ]; then
          cp "$w/seed/README.md" "$w/main/README.md"
        else
          printf 'unique primary content\n' > "$w/main/local"
        fi
        git -C "$w/main" add -A
        git -C "$w/main" commit -qm independently-local
        ;;
    esac
    local_before=$(git -C "$w/main" rev-parse HEAD)
    rc=0
    out=$(run_update "$w" --consume-origin "$target") || rc=$?
    if [ "$mode" = success ]; then
      [ "$rc" -eq 0 ] || fail 'pinned success refused'
      [ "$(git -C "$w/main" rev-parse HEAD)" = "$target" ] || fail 'pin not consumed'
      assert_contains "$out" 'restart-secondmates: fm-sm1' 'successful pin includes settled mate'
    else
      [ "$rc" -ne 0 ] || fail "unsafe pinned $mode succeeded"
      assert_not_contains "$out" 'primary-restart:' "unsafe pinned $mode emitted a primary activation verdict"
      [ "$(git -C "$w/main" rev-parse HEAD)" = "$local_before" ] || fail "unsafe pinned $mode moved primary"
      [ "$(git -C "$w/sm1" rev-parse HEAD)" = "$old" ] || fail "unsafe pinned $mode moved mate"
      case "$out" in *'restart-secondmates: fm-'*|*'nudge-secondmates: fm-'*) fail 'refusal emitted actions' ;; esac
    fi
  done
  pass 'pinned consumption rejects moving/unsafe targets before all secondmate effects'
}

assert_pinned_verdict() {
  local expected=$2
  assert_equals "$expected" "$(grep "^${expected%%:*}:" <<< "$1")" "$3"
}

test_pinned_primary_activation() {
  local w target out handover path reread
  w=$(new_world primary-activation)
  handover="$w/home/state/update-handover"
  bump_origin "$w" readme
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'docs-only consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: no' 'docs-only advance needs no primary restart'
  assert_pinned_verdict "$out" 'reread-firstmate: no' 'docs-only advance does not need a reread'

  mkdir -p "$w/seed/docs/supervision-protocols"
  printf 'Pi startup supervision instructions\n' > "$w/seed/docs/supervision-protocols/pi.md"
  if ! git -C "$w/seed" add -- docs/supervision-protocols/pi.md \
    || ! git -C "$w/seed" commit -qm pi-protocol-only \
    || ! git -C "$w/seed" push -q origin main; then
    fail 'could not publish Pi protocol-only advance'
  fi
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'Pi protocol-only consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: launch-resources-changed' 'Pi startup protocol requires handover'

  printf 'Notes about the protocol templates\n' > "$w/seed/docs/supervision-protocols/README.md"
  if ! git -C "$w/seed" add -- docs/supervision-protocols/README.md \
    || ! git -C "$w/seed" commit -qm protocol-readme-only \
    || ! git -C "$w/seed" push -q origin main; then
    fail 'could not publish protocol README-only advance'
  fi
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'protocol README-only consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: no' 'protocol README is not a startup input'

  printf '%s\n' '#!/usr/bin/env bash' 'echo "Updated startup supervision instructions"' \
    > "$w/seed/bin/fm-supervision-instructions.sh"
  chmod +x "$w/seed/bin/fm-supervision-instructions.sh"
  if ! git -C "$w/seed" add -- bin/fm-supervision-instructions.sh \
    || ! git -C "$w/seed" commit -qm supervision-renderer-only \
    || ! git -C "$w/seed" push -q origin main; then
    fail 'could not publish renderer-only advance'
  fi
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'renderer-only consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: launch-resources-changed' 'startup renderer requires handover'

  mkdir -p "$w/seed/.claude"
  printf '{"hooks":{}}\n' > "$w/seed/.claude/settings.example.json"
  bump_origin "$w" settings-example
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'Claude settings example consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: no' 'Claude settings example does not require handover'

  cp "$w/seed/.claude/settings.example.json" "$w/seed/.claude/settings.json"
  bump_origin "$w" settings-registration
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'Claude settings registration consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: launch-resources-changed' 'Claude settings registration requires handover'

  mkdir -p "$w/seed/.claude/mods/firstmate-calm/tests"
  printf '// test-only code\n' > "$w/seed/.claude/mods/firstmate-calm/tests/working-ship.test.ts"
  git -C "$w/seed" add .claude/mods/firstmate-calm/tests
  git -C "$w/seed" commit -qm calm-test-only
  git -C "$w/seed" push -q origin main
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'Calm test-only consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: no' 'Calm test-only advance needs no primary restart'

  mkdir -p "$w/seed/.claude/mods/firstmate-calm/hooks"
  printf '// launch-time code\n' > "$w/seed/.claude/mods/firstmate-calm/hooks/register.ts"
  bump_origin "$w" calm-hook
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'Calm hook consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: launch-resources-changed' 'Calm hook requires handover'

  mkdir -p "$w/seed/.pi/extensions"
  printf '// launch-time code\n' > "$w/seed/.pi/extensions/watch.ts"
  bump_origin "$w" launch
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'launch-resource consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: launch-resources-changed' 'launch resource requires handover'

  # The skill persists this same home-local handover after either origin path.
  printf 'primary-restart: pending\nsource: %s\nhead: %s\nhome: %s\nreason: launch resources changed\nremaining per-home actions: none\n' \
    "$w/main" "$target" "$w/home" > "$handover"
  out=$(run_update "$w" --consume-origin "$target") || fail 'same-pin consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: pending' 'same-pin consumption preserves deferred handover'
  bump_origin "$w" readme
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'later docs-only consumption refused'
  assert_pinned_verdict "$out" 'primary-restart: pending' 'later docs-only advance preserves deferred handover'
  assert_pinned_verdict "$out" 'reread-firstmate: no' 'known docs-only range still skips reread'

  # Model the skill marking that same record complete after verified activation.
  printf 'primary-restart: complete\nsource: %s\nhead: %s\nhome: %s\nreason: launch resources changed\nremaining per-home actions: none\n' \
    "$w/main" "$target" "$w/home" > "$handover"
  for path in AGENTS.md CLAUDE.md bin/tool.sh; do
    case "$path" in
      AGENTS.md) printf 'v2\n' > "$w/seed/$path"; reread=yes ;;
      CLAUDE.md) printf '@AGENTS.md\n' > "$w/seed/$path"; reread=yes ;;
      bin/tool.sh) printf 'echo b\n' > "$w/seed/$path"; reread=no ;;
    esac
    if ! git -C "$w/seed" add -- "$path" \
      || ! git -C "$w/seed" commit -qm "update $path only" -- "$path" \
      || ! git -C "$w/seed" push -q origin main; then
      fail "could not publish $path-only advance"
    fi
    target=$(git -C "$w/seed" rev-parse HEAD)
    out=$(run_update "$w" --consume-origin "$target") || fail "$path-only consumption refused"
    assert_pinned_verdict "$out" 'primary-restart: no' "completed handover and $path-only advance need no restart"
    assert_pinned_verdict "$out" "reread-firstmate: $reread" "$path-only advance reread verdict"
  done
  pass 'pinned activation distinguishes docs, instructions, changed launch resources and pending handover'
}

test_pinned_primary_unknown_changes() {
  local w target out real_git diff_scope
  w=$(new_world primary-unknown)
  bump_origin "$w" instr
  target=$(git -C "$w/seed" rev-parse HEAD)
  # Simulate interruption after the fast-forward, before the caller could reread.
  git -C "$w/main" pull -q --ff-only origin main || fail 'could not advance interrupted checkout'
  out=$(run_update "$w" --consume-origin "$target") || fail 'interrupted consumption retry refused'
  assert_contains "$out" 'firstmate: already current' 'retry is at the same SHA'
  assert_pinned_verdict "$out" 'reread-firstmate: yes' 'same-SHA retry rereads current instructions'
  assert_pinned_verdict "$out" 'primary-restart: activation-unproved' 'same-SHA retry cannot prove loaded activation'

  real_git=$(command -v git)
  cat > "$w/fakebin/git" <<'SH'
#!/usr/bin/env bash
if [ "$1" = -C ] && [ "$3" = diff ] && [ "$4" = --quiet ]; then
  case "${*: -2}" in
    'AGENTS.md CLAUDE.md') scope=instructions ;;
    *) scope=launch ;;
  esac
  if [ "$scope" = "$FM_TEST_FAIL_DIFF" ]; then exit 128; fi
fi
exec "$FM_TEST_REAL_GIT" "$@"
SH
  chmod +x "$w/fakebin/git"
  for diff_scope in instructions launch; do
    bump_origin "$w" readme
    target=$(git -C "$w/seed" rev-parse HEAD)
    out=$(FM_TEST_REAL_GIT="$real_git" FM_TEST_FAIL_DIFF="$diff_scope" run_update "$w" --consume-origin "$target") \
      || fail "advance with unavailable $diff_scope diff refused"
    [ "$(git -C "$w/main" rev-parse HEAD)" = "$target" ] || fail "$diff_scope diff error prevented advance"
    assert_pinned_verdict "$out" 'reread-firstmate: yes' "unavailable $diff_scope diff requires reread"
    assert_pinned_verdict "$out" 'primary-restart: activation-unproved' "unavailable $diff_scope diff cannot prove activation"
  done
  pass 'pinned consumption rereads when the range or its diff is unavailable'
}

prepare_world() {
  local w=$1
  git clone -q --bare "$w/origin.git" "$w/canonical.git"
  git clone -q "$w/canonical.git" "$w/upstream"
  git -C "$w/main" worktree add -qb integration "$w/candidate" main
  git -C "$w/candidate" remote add canonical "$w/canonical.git"
}

run_prepare() {
  local w=$1 o=$2 u=$3
  FM_ROOT_OVERRIDE="$w/candidate" FM_HOME="$w/home" FM_STATE_OVERRIDE="$w/home/state" \
    FM_DATA_OVERRIDE="$w/home/data" FM_CONFIG_OVERRIDE="$w/home/config" \
    FM_PROJECTS_OVERRIDE="$w/home/projects" "$UPDATE" --prepare-upstream \
    "$w/origin.git" main "$o" "$w/canonical.git" main "$u" "$w/attempt" 2>&1
}

test_upstream_preparation() {
  local w o u h out rc mode main_before
  for mode in contained ff divergent conflict empty interrupted; do
    w=$(new_world "prepare-$mode")
    prepare_world "$w"
    o=$(git -C "$w/main" rev-parse HEAD)
    main_before=$o
    if [ "$mode" != contained ]; then
      printf 'canonical\n' > "$w/upstream/README.md"
      git -C "$w/upstream" add -A
      git -C "$w/upstream" commit -qm upstream
      if [ "$mode" = empty ]; then
        git -C "$w/upstream" revert --no-edit HEAD >/dev/null
      fi
      git -C "$w/upstream" push -q origin main
    fi
    u=$(git -C "$w/upstream" rev-parse HEAD)
    case "$mode" in
      divergent|conflict|interrupted)
        if [ "$mode" = conflict ]; then
          printf 'fork\n' > "$w/seed/README.md"
        else
          printf '#!/usr/bin/env bash\nprintf "personal behavior\\n"\n' > "$w/seed/personal.sh"
        fi
        git -C "$w/seed" add -A
        git -C "$w/seed" commit -qm personal
        git -C "$w/seed" push -q origin main
        o=$(git -C "$w/seed" rev-parse HEAD)
        git -C "$w/candidate" fetch -q origin
        git -C "$w/candidate" merge -q --ff-only "$o"
        ;;
    esac
    if [ "$mode" = interrupted ]; then
      mkdir -p "$w/attempt"
      printf 'unrecognized interrupted evidence\n' > "$w/attempt/identity"
    fi
    rc=0
    out=$(run_prepare "$w" "$o" "$u") || rc=$?
    [ "$(git -C "$w/main" rev-parse HEAD)" = "$main_before" ] || fail 'preparation moved active primary'
    case "$out" in *restart-secondmates:*|*nudge-secondmates:*) fail 'preparation emitted lifecycle actions' ;; esac
    case "$mode" in
      conflict)
        [ "$rc" -ne 0 ] || fail 'conflict returned success'
        git -C "$w/candidate" ls-files -u | grep -q . || fail 'conflict not retained'
        [ "$(< "$w/attempt/conflicted-paths")" = README.md ] || fail 'original conflict not recorded'
        printf 'resolved\n' > "$w/candidate/README.md"
        git -C "$w/candidate" add -A
        git -C "$w/candidate" commit -qm resolution
        out=$(run_prepare "$w" "$o" "$u") || fail 'resolved candidate not inspectable'
        [ "$(< "$w/attempt/conflicted-paths")" = README.md ] || fail 'retry lost original conflicted path'
        [ "$(git -C "$w/candidate" show -s --format=%P HEAD)" = "$o $u" ] || fail 'resolved merge has wrong parents'
        ;;
      interrupted)
        [ "$rc" -ne 0 ] || fail 'unknown prior attempt accepted'
        [ "$(git -C "$w/candidate" rev-parse HEAD)" = "$o" ] || fail 'unknown attempt mutated'
        [ "$(< "$w/attempt/identity")" = 'unrecognized interrupted evidence' ] || fail 'unknown attempt overwritten'
        ;;
      *)
        [ "$rc" -eq 0 ] || fail "preparation $mode refused: $out"
        [ "$(git -C "$w/candidate" rev-parse HEAD)" = "$o" ] || fail 'preparation committed before local checks'
        [ -f "$w/attempt/conflicted-paths" ] && [ ! -s "$w/attempt/conflicted-paths" ] || fail 'clean conflict list missing or nonempty'
        if [ "$mode" != contained ]; then
          assert_not_contains "$out" 'candidate:' 'pending merge has no committed candidate'
          assert_not_contains "$out" 'tree:' 'pending merge must not report a committed tree'
          [ "$(git -C "$w/candidate" rev-parse MERGE_HEAD)" = "$u" ] || fail 'wrong pending merge target'
          git -C "$w/candidate" commit -qm integration || fail 'could not commit prepared merge'
          [ "$(git -C "$w/candidate" show -s --format=%P HEAD)" = "$o $u" ] || fail 'merge has wrong parents'
        fi
        h=$(git -C "$w/candidate" rev-parse HEAD)
        git -C "$w/candidate" merge-base --is-ancestor "$o" "$h" || fail 'fork ancestry lost'
        git -C "$w/candidate" merge-base --is-ancestor "$u" "$h" || fail 'canonical ancestry lost'
        [ "$mode" != divergent ] || [ "$(bash "$w/candidate/personal.sh")" = 'personal behavior' ] || fail 'fork behavior lost'
        out=$(run_prepare "$w" "$o" "$u") || fail 'repeated preparation refused'
        [ "$(git -C "$w/candidate" rev-parse HEAD)" = "$h" ] || fail 'repeat changed candidate'
        assert_contains "$out" "candidate: $h" 'retry identifies the committed candidate'
        assert_contains "$out" "tree: $(git -C "$w/candidate" rev-parse "$h^{tree}")" 'retry identifies its tree'
        ;;
    esac
  done
  pass 'contained/FF/divergent/conflicted/empty histories preserve ancestry, behavior and interrupted evidence'
}

test_preparation_refusals_preserve_active_sources() {
  local w o u before out rc mode
  for mode in fork-moved canonical-moved dirty detached operation shallow mismatch primary; do
    w=$(new_world "prepare-refusal-$mode")
    prepare_world "$w"
    o=$(git -C "$w/main" rev-parse HEAD)
    printf 'canonical advance\n' > "$w/upstream/README.md"
    git -C "$w/upstream" add -A
    git -C "$w/upstream" commit -qm canonical
    git -C "$w/upstream" push -q origin main
    u=$(git -C "$w/upstream" rev-parse HEAD)
    case "$mode" in
      fork-moved) bump_origin "$w" readme ;;
      canonical-moved)
        printf 'moving canonical\n' >> "$w/upstream/README.md"
        git -C "$w/upstream" add -A
        git -C "$w/upstream" commit -qm later
        git -C "$w/upstream" push -q origin main ;;
      dirty) printf 'keep local\n' > "$w/candidate/unsaved" ;;
      detached) git -C "$w/candidate" checkout -q --detach ;;
      operation) printf '%s\n' "$o" > "$(git -C "$w/candidate" rev-parse --absolute-git-dir)/MERGE_HEAD" ;;
      shallow) printf '%s\n' "$o" > "$(git -C "$w/main" rev-parse --absolute-git-dir)/shallow" ;;
      mismatch) git -C "$w/candidate" remote set-url canonical "$w/origin.git" ;;
    esac
    before=$(git -C "$w/candidate" rev-parse HEAD)
    rc=0
    if [ "$mode" = primary ]; then
      out=$(FM_ROOT_OVERRIDE="$w/main" FM_HOME="$w/home" FM_STATE_OVERRIDE="$w/home/state" \
        FM_DATA_OVERRIDE="$w/home/data" FM_CONFIG_OVERRIDE="$w/home/config" FM_PROJECTS_OVERRIDE="$w/home/projects" \
        "$UPDATE" --prepare-upstream "$w/origin.git" main "$o" "$w/canonical.git" main "$u" "$w/attempt" 2>&1) || rc=$?
    else
      out=$(run_prepare "$w" "$o" "$u") || rc=$?
    fi
    [ "$rc" -ne 0 ] || fail "unsafe preparation $mode succeeded: $out"
    [ "$(git -C "$w/main" rev-parse HEAD)" = "$o" ] || fail "unsafe preparation $mode moved active primary"
    [ "$(git -C "$w/candidate" rev-parse HEAD)" = "$before" ] || fail "unsafe preparation $mode moved candidate"
    case "$out" in *restart-secondmates:*|*nudge-secondmates:*) fail 'preparation refusal emitted lifecycle actions' ;; esac
  done
  pass 'moving identities, dirty/detached/active/shallow/mismatched and primary preparation refuse without active-source effects'
}

test_standalone_secondmate_keeps_own_origin() {
  local w target own out
  w=$(new_world distinct-origin)
  git clone -q --bare "$w/origin.git" "$w/independent.git"
  git clone -q "$w/independent.git" "$w/own-seed"
  git clone -q "$w/independent.git" "$w/sm2"
  printf 'sm2\n' > "$w/sm2/.fm-secondmate-home"
  printf 'window=main:fm-sm2\nendpoint_task_id=sm2\nkind=secondmate\nharness=claude\nhome=%s/sm2\nworktree=%s/sm2\nproject=%s/sm2\n' "$w" "$w" "$w" > "$w/home/state/sm2.meta"
  printf 'fm-sm2\n' >> "$w/fake/windows"
  printf 'independent origin\n' >> "$w/own-seed/README.md"
  git -C "$w/own-seed" add -A
  git -C "$w/own-seed" commit -qm independent
  git -C "$w/own-seed" push -q origin main
  own=$(git -C "$w/own-seed" rev-parse HEAD)
  bump_origin "$w" instr
  target=$(git -C "$w/seed" rev-parse HEAD)
  out=$(run_update "$w" --consume-origin "$target") || fail 'mixed-origin consumption refused'
  [ "$(git -C "$w/main" rev-parse HEAD)" = "$target" ] || fail 'primary pin not consumed'
  [ "$(git -C "$w/sm2" rev-parse HEAD)" = "$own" ] || fail 'standalone mate did not consume its own origin'
  [ "$(git -C "$w/sm2" remote get-url origin)" = "$w/independent.git" ] || fail 'standalone origin rewritten'
  assert_contains "$out" 'restart-secondmates: fm-sm2' 'independently settled mate still restarts'
  pass 'pinned primary consumption preserves a standalone secondmate distinct origin and source result'
}

test_upstream_preparation
test_preparation_refusals_preserve_active_sources
test_pinned_consumption
test_pinned_primary_activation
test_pinned_primary_unknown_changes
test_standalone_secondmate_keeps_own_origin
# --- self-update source helpers -------------------------------------------

# Add a standalone-clone secondmate home (its own object store, unlike add_sm's
# linked worktree), plus its state meta. Args: world id.
add_standalone_sm() {
  local w=$1 id=$2
  git clone -q "$w/origin.git" "$w/$id"
  git -C "$w/$id" remote set-head origin main >/dev/null 2>&1 || true
  {
    printf 'window=main:fm-%s\n' "$id"
    printf 'endpoint_task_id=%s\n' "$id"
    printf 'worktree=%s/%s\n' "$w" "$id"
    printf 'project=%s/%s\n' "$w" "$id"
    printf 'kind=secondmate\n'
    printf 'harness=claude\n'
    printf 'home=%s/%s\n' "$w" "$id"
  } > "$w/home/state/$id.meta"
  printf 'fm-%s\n' "$id" >> "$w/fake/windows"
  printf '%s\n' "$id" > "$w/$id/.fm-secondmate-home"
}

# Create a bare fork whose `carry` branch is origin's current main plus one
# carried commit touching the instruction surface, and add it to the primary
# as the remote `fork`. Echoes the carry commit.
add_fork_carry() {
  local w=$1 carry
  git init -q --bare "$w/fork.git"
  git -C "$w/seed" pull -q origin main >/dev/null 2>&1 || true
  git -C "$w/seed" checkout -q -b carry-work
  printf 'carried\n' >> "$w/seed/AGENTS.md"
  printf 'echo carried\n' > "$w/seed/bin/tool.sh"
  git -C "$w/seed" add -A
  git -C "$w/seed" commit -qm carried-fix
  git -C "$w/seed" push -q "$w/fork.git" carry-work:carry
  carry=$(git -C "$w/seed" rev-parse HEAD)
  git -C "$w/seed" checkout -q main
  git -C "$w/main" remote add fork "$w/fork.git"
  printf '%s\n' "$carry"
}

write_source() {
  mkdir -p "$1/home/config"
  printf '%s\n' "$2" > "$1/home/config/self-update-source"
}

# --- T13: the primary follows the configured branch; secondmates follow it ---
test_self_update_source_follows_branch() {
  local w out carry
  w=$(new_world t13)
  add_sm "$w" sm1
  add_standalone_sm "$w" sm2
  carry=$(add_fork_carry "$w")
  # origin also moves, and that commit is NOT in the carry branch, so landing
  # on it would prove origin was used.
  bump_origin "$w" readme
  write_source "$w" "fork carry"

  out=$(run_update "$w")

  assert_contains "$out" "self-update source: fork carry" "the configured source is announced"
  assert_contains "$out" "firstmate: updated " "the primary advanced"
  assert_equals "$(git -C "$w/main" rev-parse HEAD)" "$carry" "the primary did not land on the configured branch"
  [ "$(git -C "$w/main" symbolic-ref --short HEAD 2>/dev/null)" = "main" ] \
    || fail "the primary left its default branch"
  assert_equals "$(git -C "$w/sm1" rev-parse HEAD)" "$carry" "a linked-worktree secondmate did not follow the primary"
  assert_equals "$(git -C "$w/sm2" rev-parse HEAD)" "$carry" "a standalone-clone secondmate did not follow the primary"
  assert_contains "$out" "reread-firstmate: yes" "the carried instruction change triggers a reread"
  assert_contains "$out" "fm-sm1" "the linked secondmate is routed for restart"
  assert_contains "$out" "fm-sm2" "the standalone secondmate is routed for restart"
  assert_not_contains "$out" "nudge-secondmates: fm" "restartable mates are not nudged"

  # Removing the file returns to origin; the carried commit is not in origin, so
  # that path now reports divergence and moves nothing.
  rm "$w/home/config/self-update-source"
  out=$(run_update "$w")
  assert_not_contains "$out" "self-update source:" "an absent file must not announce a source"
  assert_contains "$out" "firstmate: skipped: diverged from origin/main" "without the file the origin path is used"
  assert_equals "$(git -C "$w/main" rev-parse HEAD)" "$carry" "the origin path moved a diverged primary"
  pass "T13 config/self-update-source moves the primary and its local secondmates to that branch"
}

# --- T14: an unusable config refuses before anything moves ------------------
test_self_update_source_refuses_unusable_config() {
  local w before value rc err
  w=$(new_world t14)
  add_sm "$w" sm1
  add_fork_carry "$w" >/dev/null
  bump_origin "$w" instr
  before=$(git -C "$w/main" rev-parse HEAD)

  for value in "nosuchremote carry" "fork" "fork carry extra" "fork bad..branch" $'fork carry\nfork other'; do
    write_source "$w" "$value"
    err=$(PATH="$w/fakebin:$PATH" FM_FAKE_DIR="$w/fake" \
      FM_ROOT_OVERRIDE="$w/main" FM_HOME="$w/home" "$UPDATE" 2>&1 >/dev/null)
    rc=$?
    [ "$rc" -ne 0 ] || fail "an unusable self-update source ($value) did not refuse"
    assert_contains "$err" "config/self-update-source" "the refusal ($value) must name the file"
    assert_equals "$(git -C "$w/main" rev-parse HEAD)" "$before" "the primary moved despite an unusable source ($value)"
    assert_equals "$(git -C "$w/sm1" rev-parse HEAD)" "$before" "a secondmate moved despite an unusable source ($value)"
  done
  pass "T14 an unusable config/self-update-source refuses without falling back to origin"
}

# --- T15: a rewritten (non-fast-forward) branch is skipped, never forced -------
test_self_update_source_rewrite_is_skipped() {
  local w out carry other
  w=$(new_world t15)
  add_sm "$w" sm1
  carry=$(add_fork_carry "$w")
  write_source "$w" "fork carry"
  out=$(run_update "$w")
  assert_equals "$(git -C "$w/main" rev-parse HEAD)" "$carry" "setup: the primary did not reach the branch"

  # Replace the branch with an unrelated line of history.
  git -C "$w/seed" checkout -q -b rewritten "$carry~1"
  printf 'other\n' >> "$w/seed/README.md"
  git -C "$w/seed" add -A
  git -C "$w/seed" commit -qm rewritten
  git -C "$w/seed" push -q -f "$w/fork.git" rewritten:carry
  other=$(git -C "$w/seed" rev-parse HEAD)

  out=$(run_update "$w")

  assert_contains "$out" "firstmate: skipped: diverged from refs/remotes/fork/carry" "a rewritten branch must be skipped"
  assert_equals "$(git -C "$w/main" rev-parse HEAD)" "$carry" "the primary was moved off its commit"
  assert_not_equals "$(git -C "$w/main" rev-parse HEAD)" "$other" "the primary was forced to the rewritten branch"
  assert_contains "$out" "secondmate sm1: already current" "a secondmate stays on the primary's unchanged commit"
  pass "T15 a non-fast-forward self-update source is skipped, never forced"
}

test_pinned_consumption_ignores_optional_source() {
  local w carry target out value own
  for value in 'fork carry' 'unknown malformed extra'; do
    w=$(new_world "pinned-source-${value%% *}")
    add_sm "$w" sm1
    add_standalone_sm "$w" sm2
    git clone -q --bare "$w/origin.git" "$w/independent.git"
    git clone -q "$w/independent.git" "$w/own-seed"
    git -C "$w/sm2" remote set-url origin "$w/independent.git"
    printf 'independent\n' >> "$w/own-seed/README.md"
    git -C "$w/own-seed" add -A
    git -C "$w/own-seed" commit -qm independent
    git -C "$w/own-seed" push -q origin main
    own=$(git -C "$w/own-seed" rev-parse HEAD)
    carry=$(add_fork_carry "$w")
    bump_origin "$w" readme
    target=$(git -C "$w/seed" rev-parse HEAD)
    write_source "$w" "$value"
    out=$(run_update "$w" --consume-origin "$target") || fail "pinned source refused: $out"
    assert_equals "$target" "$(git -C "$w/main" rev-parse HEAD)" 'pin must override optional source'
    assert_not_equals "$carry" "$(git -C "$w/main" rev-parse HEAD)" 'configured branch replaced pin'
    assert_equals "$target" "$(git -C "$w/sm1" rev-parse HEAD)" 'linked mate must consume origin'
    assert_equals "$own" "$(git -C "$w/sm2" rev-parse HEAD)" 'standalone mate lost its own origin target'
    assert_not_contains "$out" 'self-update source:' 'pinned consumption must not announce optional source'
  done
  pass 'explicit pinned consumption ignores valid or malformed optional source and keeps independent origins'
}

test_pinned_consumption_ignores_optional_source
test_updates_main_and_secondmate
test_reread_gate_is_instruction_only
test_bin_only_advance_restarts
test_unprovable_runtime_gets_fallback_nudge
test_dead_secondmate_gets_no_action
test_legacy_remote_advance_restarts
test_dirty_secondmate_skipped
test_diverged_secondmate_skipped
test_squash_merged_divergence_reconciles
test_already_current_secondmate_still_restarts
test_already_current_unprovable_mate_is_nudged
test_registry_backstop_dedup_and_self_exclusion
test_firstmate_wrong_branch_skipped
test_firstmate_detached_head_skipped
test_unsafe_secondmate_home_skipped_before_git_update
test_primary_update_rebinds_local_watch
test_self_update_source_follows_branch
test_self_update_source_refuses_unusable_config
test_self_update_source_rewrite_is_skipped

echo "# all fm-update tests passed"
