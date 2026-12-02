#!/usr/bin/env bash
# tests/lib.sh - shared primitives for firstmate behavior tests.
#
# Source this from a test file:
#   # shellcheck source=tests/lib.sh
#   . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
#
# It provides the boilerplate every test file used to re-roll: ok/not-ok
# reporters, TAP plan and completion (fm_test_run), a self-cleaning temp root,
# fakebin/PATH-shim helpers, deterministic git identity and fixture builders,
# state/<id>.meta writers, and the common string/exit-code/file assertions. Shared fake-toolchain and spawn-world
# builders live in tests/fixtures.sh; wake-queue mocks in wake-helpers.sh;
# secondmate-lifecycle mocks in secondmate-helpers.sh; supervision-host
# fixtures in supervision-host-helpers.sh. Suite-specific fakes
# that encode a single test's terminal or lifecycle assumptions still belong
# with the tests that own them.
#
# ROOT is exported as the firstmate repo root (this file lives in tests/), so a
# sourcing test can use "$ROOT/bin/..." without recomputing it.

# Idempotent guard: behavior-area helper files (secondmate-helpers.sh,
# wake-helpers.sh, fixtures.sh) source this library for ROOT/fail/pass, and the
# test that includes them may also source it directly. Re-sourcing must not wipe
# the registered-cleanup array or reset state.
if [ -n "${FM_TEST_LIB_SOURCED:-}" ]; then
  return 0
fi
FM_TEST_LIB_SOURCED=1

# Pin the fixture umask. Firstmate's state-root and process-event contracts
# refuse group- or world-writable state directories, and a permissive ambient
# umask (e.g. 0002) makes every `mkdir state` fixture fail that contract before
# the behavior under test can even run. 022 is the conventional default this
# suite's fixtures were written against.
umask 022

# Resolve the repo root from this library's own location. Consumed by sourcing
# test files, not by this library, so it reads as "unused" here.
# shellcheck disable=SC2034
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=bin/fm-test-scratch-lib.sh
. "$ROOT/bin/fm-test-scratch-lib.sh"
fm_test_export_boundaries "$ROOT" || exit "$?"
readonly FM_TEST_PARENT_BOUNDARIES
FM_TEST_TMPDIR=$(fm_test_validate_scratch_base "$ROOT" "${TMPDIR:-/tmp}") || exit "$?"
export TMPDIR="$FM_TEST_TMPDIR" TMP="$FM_TEST_TMPDIR" TEMP="$FM_TEST_TMPDIR"

# Fixture Git isolation for every suite that reaches this library; the helper's
# header owns the invariant and the layers it deliberately leaves in force.
# shellcheck source=tests/git-config-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/git-config-helpers.sh"

# Exempt firstmate's own test suite from the gate-lifecycle refusal
# (bin/fm-gate-refuse-lib.sh). The no-mistakes gate runs this suite FROM a gate
# worktree - the exact environment that guard refuses - so without this every
# test that drives the real fm-spawn/fm-send/fm-teardown would be refused during
# firstmate's own validation. A confused gate agent never sources this helper, so
# the boundary against the real hazard is unaffected. tests/fm-gate-refuse.test.sh
# strips this to verify real refusal.
export FM_GATE_REFUSE_BYPASS=1

# Arms the test-only seams bin/ scripts expose (e.g. fm-afk-launch.sh's
# FM_TEST_HARNESS harness pin). Normal primary launches do not arm it, so a
# leaked harness pin alone stays inert outside a suite.
export FM_TEST_SEAM=1

# Clear the task-worker marker bin/fm-spawn.sh exports into ship and scout
# panes. This suite builds git-init fixture repositories whose primary checkout
# it runs a copied bin/fm-test-run.sh in, and that runner refuses the primary
# under the marker. A case that verifies the refusal sets FM_TASK_ID itself.
unset FM_TASK_ID

# Clear the launcher identity, terminal marker, runtime-backend selector, and
# home/state overrides a suite inherits from the terminal that started it. A
# session running inside herdr exports HERDR_ENV/HERDR_PANE_ID/HERDR_SOCKET_PATH/...
# into every child process, an operator or lab shell may export FM_BACKEND (as
# bin/fm-live-lab.sh's lab environment does), which outranks config/backend and
# runtime auto-detection, and a supervisor's own shell may export a home or
# state override. Spawn and backend fixtures then bind to the host's REAL herdr
# session instead of the isolated one their case creates: on a herdr-hosted
# machine several spawn/backend suites failed with `herdr launcher pane '...'
# belongs to the server at ... not session 'default'`, or recorded a real
# workspace's pane path as a fixture worktree,
# while the same suites passed in CI. bin/fm-test-run.sh already clears the
# overrides and FM_BACKEND per worker; this covers a direct run and the herdr
# identity, so every suite that sources this library starts from the environment
# CI gives it. A case that deliberately exercises a launcher identity, a backend,
# or a home/state override exports its own value after this point (or inside its
# own subshell).
unset HERDR_ENV HERDR_PANE_ID HERDR_TAB_ID HERDR_WORKSPACE_ID HERDR_SOCKET_PATH \
  HERDR_SESSION HERDR_BIN_PATH TERM_PROGRAM \
  FM_BACKEND FM_HOME FM_ROOT FM_ROOT_OVERRIDE FM_STATE_OVERRIDE FM_DATA_OVERRIDE \
  FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE

# Clear the tasks-axi env overrides. An operator shell exports TASKS_AXI_FILE
# (and may export TASKS_AXI_BACKEND) at its real home's backlog, and tasks-axi
# resolves that env AHEAD of the .tasks.toml a fixture copies, so a suite that
# seeds a temp home with bare `tasks-axi` would silently write the operator's
# live backlog instead - tests/fm-public-followup.test.sh did exactly that. Every
# fixture addresses its own data/backlog.md through its copied .tasks.toml, an
# explicit --file, or bin/fm-tasks-axi.sh; a case that verifies the wrapper
# against an ambient override sets TASKS_AXI_FILE itself.
unset TASKS_AXI_FILE TASKS_AXI_BACKEND

# Clear the Rex block identity an operator's terminal exports. Run directly
# inside a Rex block, the suite would otherwise auto-detect the rex backend
# (bin/fm-backend.sh's fm_backend_detect) and place fixture tasks into the
# operator's live Rex session. REX_BIN_DIR stays so the real-server smoke test
# can find the CLI; a case that verifies detection sets these itself.
unset REX_SESSION REX_BLOCK

# Clear the contributions reply-age override an operator shell exports; a
# positive value adds a read to the contributions poll and changes the poll
# cases' results. tests/fm-contributions.test.sh sets it in the cases that need it.
unset FM_CONTRIBUTIONS_REPLY_AGE

# Write the tracked default backlog configuration into a fixture home. Never copy
# "$ROOT/.tasks.toml": an operator's primary checkout keeps a gitignored override
# there (for example a beads backend at its live backlog), so a copy points the
# fixture at the operator's queue and produces false failures. This mirrors the
# tracked .tasks.toml defaults.
fm_test_tasks_toml() {  # <destination-file>
  cat > "$1" <<'TOML'
backend = "markdown"

[markdown]
path = "data/backlog.md"
archive = "data/done-archive.md"
done_keep = 10
TOML
}

# --- reporters --------------------------------------------------------------

fail() {
  printf 'not ok - %s\n' "$1" >&2
  exit 1
}

pass() {
  printf 'ok - %s\n' "$1"
}

# fm_test_run <test-function>...
# Print a TAP plan 1..N derived from the function names (N is $#), run each
# function (each must emit exactly one `ok - ` line via pass), then print
# FM_TEST_COMPLETE. Adding a test is adding a name to this call; N is not a
# separately maintained numeral. The names given are the names run.
# bin/fm-test-tap-verify.sh is the completeness checker the stock macOS Bash
# job uses against that plan and marker.
fm_test_run() {
  local name kind
  [ "$#" -gt 0 ] || fail "fm_test_run: no tests registered"
  printf '1..%s\n' "$#"
  while [ "$#" -gt 0 ]; do
    name=$1
    shift
    kind=$(type -t "$name" 2>/dev/null || true)
    [ "$kind" = function ] || fail "fm_test_run: $name is not a function"
    "$name"
  done
  printf 'FM_TEST_COMPLETE\n'
}

# Harness argument assertions reuse the emitted prefix rather than duplicating
# its per-spawn env-file path. The dispatch suite executes it separately to prove
# credential preservation, hooks-path selection and invalid-count refusal.
fm_test_launch_git_prefix() {  # <launch>
  local launch=$1 helper tail end=' || return 1 2>/dev/null || exit 1; '
  case "$launch" in
    *' env-file '*"$end"*) ;;
    *) fail "launch has no complete Git configuration prefix" ;;
  esac
  helper=${launch%%' env-file '*}
  helper=${helper##*; }
  tail=${launch#*' env-file '}
  tail=${tail%%"$end"*}
  printf '%s env-file %s%s' "$helper" "$tail" "$end"
}

# The launch with its OSC 7501 reporter frame removed: the arm statement ending
# the first line and the disarm line after the agent command. Suites asserting
# the exact launch compare the rest in its one-line shape; an empty launch
# stays empty so "nothing was sent" assertions still hold.
fm_test_launch_unframe() {  # <launch>
  local launch=$1 nl=$'\n' head body last
  [ -n "$launch" ] || return 0
  case "$launch" in
    *fm-osc7501.sh*' arm --task '*" || true$nl"*"$nl"*fm-osc7501.sh*' disarm --state '*' || true'*) ;;
    *) fail "launch has no OSC 7501 arm/disarm frame: $launch" ;;
  esac
  head=${launch%%"$nl"*}
  body=${launch#*"$nl"}
  last=${body##*"$nl"}
  body=${body%"$nl"*}
  printf '%s; %s%s' "${head%; *fm-osc7501.sh*}" "$body" "${last##*' || true'}"
}

# The command a pane runs after the launch's Git configuration prefix and its
# leading export statements, for suites that split it into arguments.
fm_test_launch_command() {  # <launch>
  local command=$1 end=' || return 1 2>/dev/null || exit 1; '
  case "$command" in *"$end"*) command=${command#*"$end"} ;; esac
  while [[ "$command" == export\ *\;* ]]; do
    command=${command#*; }
  done
  printf '%s' "$command"
}

# --- self-cleaning temp root ------------------------------------------------
#
# fm_test_tmproot <prefix> echoes a fresh temp dir and registers it for removal
# on EXIT/INT/TERM. A test file that needs extra teardown (e.g. killing a
# daemon) should define its own EXIT trap and call fm_test_cleanup from inside
# it so registered dirs are still removed.
#
# The call site is almost always `TMP_ROOT=$(fm_test_tmproot prefix)`, which
# forks a subshell to capture stdout. Anything that function does to the
# current shell's state - an array append, a trap - dies with that subshell
# and never reaches the real caller, so registration cannot go through
# in-process state. `$$` is the one thing bash keeps stable across that
# boundary (it always resolves to the invoking shell's PID, not the
# subshell's - see `man bash` on `$$`), so fm_test_tmproot records the
# directory in a `$$`-keyed registry file instead, and the trap that reaps
# that file is armed once, here, at source time - which always runs in the
# real caller, never a subshell.

FM_TEST_CLEANUP_DIRS=()
FM_TEST_CLEANUP_DONE=0

fm_test_pid_identity() {
  local pid=$1
  FM_STATE_OVERRIDE="$FM_TEST_TMPDIR" bash -c \
    '. "$1"; fm_pid_identity "$2"' _ "$ROOT/bin/fm-wake-lib.sh" "$pid"
}

# Mail fixtures stub the transport script on PATH, not the interpreter used
# by the actual queue I/O. Forward other Python invocations to the real tool.
fm_test_isolate_mail_python_stub() {
  FM_TEST_REAL_PYTHON=$(command -v python3) || fail 'python3 required for mail fixtures'
  export FM_TEST_REAL_PYTHON
  # shellcheck disable=SC2329 # Invoked by child Bash processes after export.
  python3() {
    case "$1" in
      */fm-mail.py)
        if command -v fm-test-mail-python3 >/dev/null; then
          fm-test-mail-python3 "$@"
        else
          "$FM_TEST_REAL_PYTHON" "$@"
        fi ;;
      *) "$FM_TEST_REAL_PYTHON" "$@" ;;
    esac
  }
  export -f python3
}

FM_TEST_OWNER_IDENTITY=$(fm_test_pid_identity "$$") || {
  printf 'could not identify fixture owner process %s\n' "$$" >&2
  return 1
}

# --- process-event runner reaping -------------------------------------------
#
# A process-event runner is detached into its own process group and reparents to
# init, so removing a fixture directory does not stop one: only sweeping the home
# that owns it does. Registration goes through a `$$`-keyed registry file for the
# same reason the temp roots do - a fixture home is almost always built inside a
# command substitution (`home=$(make_home x)`), and an array append there never
# reaches the caller, so a suite that tracked its homes in a shell array was
# silently tracking nothing and left every runner it started behind.
#
# The sweep is scoped to the exact home (and its claim root when the suite uses a
# private one). It never matches on a script or process name, which would reach
# into another home's live runners.


fm_test_track_procevent_home() {  # <home> [claim-root]
  [ -n "${1:-}" ] || return 1
  printf '%s\t%s\n' "$1" "${2-}" >> "$FM_TEST_PROCEVENT_REGISTRY"
}

fm_test_reap_procevent_homes() {
  local home claim_root seen=$'\n'
  [ -f "$FM_TEST_PROCEVENT_REGISTRY" ] || return 0
  while IFS=$'\t' read -r home claim_root; do
    [ -n "$home" ] || continue
    case "$seen" in *$'\n'"$home"$'\n'*) continue ;; esac
    seen+="$home"$'\n'
    [ -d "$home/state/procevent" ] || continue
    if [ -n "$claim_root" ]; then
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_PROCEVENT_CLAIM_ROOT="$claim_root" \
        "$ROOT/bin/fm-procevent.sh" sweep-home >/dev/null 2>&1 || true
    else
      FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
        "$ROOT/bin/fm-procevent.sh" sweep-home >/dev/null 2>&1 || true
    fi
  done < "$FM_TEST_PROCEVENT_REGISTRY"
  rm -f "$FM_TEST_PROCEVENT_REGISTRY"
}

# --- armed watcher reaping ----------------------------------------------------
#
# A real bin/fm-watch.sh a suite arms for a temporary home is a long-lived
# process that outlives the test on its own; only stopping the exact watcher the
# home's lock names ends it. Registration goes through a `$$`-keyed registry
# file for the same reason the runners above do. The reap is scoped to each
# tracked state directory: it reads the home that watcher recorded in its own
# lock and drives the arm's home-scoped --stop against it, which identity-checks
# the pid before signalling, so it never matches on a script or process name and
# never reaches another home's watcher. A tracked state directory a test already
# deleted has no lock and is skipped; that watcher exits on its own home-gone
# check within one poll.


fm_test_track_watcher_state() {  # <state-dir>
  [ -n "${1:-}" ] || return 1
  printf '%s\n' "$1" >> "$FM_TEST_WATCHER_REGISTRY"
}

fm_test_reap_watchers() {
  local state lock_home seen=$'\n'
  [ -f "$FM_TEST_WATCHER_REGISTRY" ] || return 0
  while IFS= read -r state; do
    [ -n "$state" ] || continue
    case "$seen" in *$'\n'"$state"$'\n'*) continue ;; esac
    seen+="$state"$'\n'
    [ -f "$state/.watch.lock/pid" ] || continue
    # A fixture that fabricates a lock naming this test process (the
    # drain-liveness assertion writes $$ with the runner's own identity) is not
    # an armed watcher. Stopping it would signal the runner, and the suite's
    # TERM trap re-enters this reap, looping forever. Never reap our own pid.
    [ "$(cat "$state/.watch.lock/pid" 2>/dev/null || true)" != "$$" ] || continue
    lock_home=$(cat "$state/.watch.lock/fm-home" 2>/dev/null || true)
    [ -n "$lock_home" ] || continue
    FM_HOME="$lock_home" FM_STATE_OVERRIDE="$state" \
      "$ROOT/bin/fm-watch-arm.sh" --stop >/dev/null 2>&1 || true
  done < "$FM_TEST_WATCHER_REGISTRY"
  rm -f "$FM_TEST_WATCHER_REGISTRY"
}

# Ceiling on how long a fixture's blocking stub may keep polling. A stub that
# waits for a trigger file by re-running `sleep` is a high-frequency source of
# process spawns, and one that outlives its test - because the test was killed
# before any cleanup ran - is what turned leftover fixtures into a host-wide
# process storm. Every blocking stub this suite writes stops itself at this
# bound, so an escaped one is bounded in duration and cost on its own, before
# its owner's guard reaps it.
FM_TEST_STUB_MAX_BLOCK_SECONDS=${FM_TEST_STUB_MAX_BLOCK_SECONDS:-120}
export FM_TEST_STUB_MAX_BLOCK_SECONDS
# The suite's own pid, for a polling fixture to stop once its suite is gone
# (`kill -0 "$FM_TEST_SUITE_PID"` in its loop condition), which bounds it to one
# poll past a runner killed too hard for any cleanup to run.
FM_TEST_SUITE_PID=$$
export FM_TEST_SUITE_PID

# fm_test_nonplatform_binary <binary> <dir>: print a path that runs <binary> as
# a non-platform process. macOS hides a platform binary's environment from
# `ps -E`, so a holder whose environment a fixture must read cannot run Apple's
# own copy, such as /usr/bin/jq. On Darwin this copies <binary> into <dir> and
# ad-hoc signs the copy, which drops its platform identity; elsewhere it prints
# <binary> unchanged.
fm_test_nonplatform_binary() {
  local bin=$1 dir=$2 copy
  [ "$(uname -s)" = Darwin ] || { printf '%s\n' "$bin"; return 0; }
  copy="$dir/$(basename "$bin")-nonplatform"
  cp "$bin" "$copy" || return 1
  codesign --force --sign - "$copy" >/dev/null 2>&1 || return 1
  printf '%s\n' "$copy"
}

# --- fixture-root process reaping -------------------------------------------
fm_test_msys_cmdline() {
  local arg found=0
  while IFS= read -r -d '' arg || [ -n "$arg" ]; do
    [ -z "$arg" ] || found=1
    arg=${arg//$'\n'/ }
    arg=${arg//$'\r'/ }
    printf '%s ' "$arg"
  done 2>/dev/null < "/proc/$1/cmdline"
  [ "$found" -eq 1 ]
}

fm_test_process_inventory() {
  local kind=$1 snapshot pid parent
  case "$(uname -s)" in
    CYGWIN*|MINGW*|MSYS*)
      snapshot=$(LC_ALL=C ps -e 2>/dev/null) || return 1
      snapshot=$(awk '
        NR == 1 { if ($1 != "PID" || $2 != "PPID" || $3 != "PGID") exit 1; next }
        {
          sub(/^[[:blank:]]*[^0-9[:blank:]][[:blank:]]*/, "")
          if ($1 ~ /^[1-9][0-9]*$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/) print $1, $2, $3
        }' <<<"$snapshot") || return 1
      if [ "$kind" = args ]; then
        local found=0
        while read -r pid parent _; do
          [ -n "$pid" ] || continue
          printf '%s %s ' "$pid" "$parent"
          if fm_test_msys_cmdline "$pid"; then
            [ "$pid" != "$$" ] || found=1
          elif [ "$pid" = "$$" ]; then
            return 1
          fi
          printf '\n'
        done <<<"$snapshot"
        [ "$found" -eq 1 ]
        return "$?"
      fi
      ;;
    *)
      case "$kind" in
        args) snapshot=$(LC_ALL=C ps -ww -eo pid=,ppid=,args= 2>/dev/null) || return 1 ;;
        groups) snapshot=$(LC_ALL=C ps -eo pid=,ppid=,pgid= 2>/dev/null) || return 1 ;;
      esac
      ;;
  esac
  awk -v self="$$" '$1 == self && $2 ~ /^[0-9]+$/ { found=1 } END { exit !found }' <<<"$snapshot" || return 1
  printf '%s\n' "$snapshot"
}

#
# A fixture process whose command line names a fixture root - a stub, a script
# run from a fixture checkout whose bin links back here, or a fake harness
# session - can reparent to init and keep polling after its test ends, and
# removing the root only turns its wait into one that can never finish. Before a
# root is removed, every process naming that exact mktemp root is signalled,
# TERM and then KILL, each followed by a bounded 2s wait. The match is the
# unique per-run root path, never a script or process name, so it cannot reach
# another home's processes; this shell and its ancestors are never signalled.
fm_test_reap_root_processes() {  # <root>...
  local root roots='' pids signal i snapshot
  for root; do
    case "$root" in *$'\n'*) return 1 ;; esac
    [ -n "${root%/}" ] && roots+="${root%/}/"$'\n'
  done
  [ -n "$roots" ] || return 0
  for signal in TERM KILL; do
    i=0
    while [ "$i" -lt 20 ]; do
      snapshot=$(fm_test_process_inventory args) || return 1
      pids=$(FM_TEST_REAP_ROOTS="$roots" awk -v self="$$" '
        BEGIN { count=split(ENVIRON["FM_TEST_REAP_ROOTS"], roots, "\n") }
        $1 ~ /^[1-9][0-9]*$/ && $2 ~ /^[0-9]+$/ {
          parent[$1]=$2
          for (j=1; j<=count; j++) {
            if (roots[j] != "" && index($0, roots[j])) { matches[$1]=1; break }
          }
        }
        END {
          for (pid=self; pid>1; pid=parent[pid]) {
            if (!(pid in parent) || seen[pid]++) exit 1
            delete matches[pid]
          }
          delete matches[1]
          for (pid in matches) print pid
        }' <<<"$snapshot") || return 1
      [ -n "$pids" ] || return 0
      # shellcheck disable=SC2086 # one argument per pid
      [ "$i" -gt 0 ] || kill -s "$signal" $pids 2>/dev/null
      sleep 0.1
      i=$((i + 1))
    done
  done
  return 1
}

fm_test_owns_registered_root() {
  local dir=$1 marker="$1/.fm-test-fixture" owner identity
  case "$dir" in /*) ;; *) return 1 ;; esac
  [ -d "$dir" ] && [ ! -L "$dir" ] && [ -O "$dir" ] || return 1
  [ -f "$marker" ] && [ ! -L "$marker" ] && [ -O "$marker" ] || return 1
  { IFS= read -r owner && IFS= read -r identity; } < "$marker" || return 1
  [ "$owner" = "$$" ] && [ "$identity" = "$FM_TEST_OWNER_IDENTITY" ] || return 1
  # A registered path was published physically; do not traverse a changed alias.
  [ "$(CDPATH='' cd -P -- "$dir" && pwd -P)" = "$dir" ]
}

fm_test_write_live_jobs() {
  # In an EXIT trap, Bash can still list completed jobs in `jobs -p`.
  # Keep the running and stopped jobs, not completed job-table entries.
  { jobs -pr && jobs -ps; } > "$1"
}

fm_test_drain_fixture_jobs() {
  local jobs_file="$FM_TEST_REGISTRY_DIR/jobs" pid row parent group start snapshot
  local -a records=()
  fm_test_write_live_jobs "$jobs_file" || return 1
  [ -s "$jobs_file" ] || return 0
  snapshot=$(fm_test_process_inventory groups) || return 1
  while IFS= read -r pid; do
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    row=$(awk -v pid="$pid" '$1 == pid { print $2, $3; exit }' <<<"$snapshot") || return 1
    read -r parent group <<<"$row"
    # Without job control a child shares the suite's group. Don't signal it
    # as a group; the final job inventory below will require retention.
    [ "$parent" = "$$" ] && [ "$group" = "$pid" ] || continue
    start=$(fm_test_owner_start "$pid" "$FM_TEST_REGISTRY_DIR") || continue
    records+=("$UID|$pid|$group|$start")
  done < "$jobs_file"
  fm_test_drain_groups "$FM_TEST_REGISTRY_DIR" ${records[@]+"${records[@]}"} || return 1
  fm_test_write_live_jobs "$jobs_file" && [ ! -s "$jobs_file" ]
}

# Normal cleanup and orphan recovery use this check for helpers whose cwd
# is their only visible link to scratch. A matching cwd or a failed scan
# blocks removal. On Linux the scan checks only readable cwd links of
# same-UID processes; a helper with a denied link can go undetected.
fm_test_scratch_has_no_users() (
  [ "$#" -gt 0 ] || return 0
  if [ "$OSTYPE" = linux-gnu ] || [[ "$OSTYPE" == linux-* ]]; then
    python3 - "$@" <<'PY'
import os
import sys

roots = tuple(map(os.fsencode, sys.argv[1:]))

def matches(path):
    return any(path == root or path.startswith(root + b'/') for root in roots)

with os.scandir(b'/proc') as processes:
    for process in processes:
        if not process.name.isdigit():
            continue
        try:
            if process.stat().st_uid != os.geteuid():
                continue
            cwd = process.path + b'/cwd'
            try:
                path = os.readlink(cwd)
            except PermissionError:
                # Linux can deny cwd access even to the link's owner.
                # This entry must not prevent checking the rest of /proc.
                continue
            if matches(path):
                sys.exit(1)
        except (FileNotFoundError, ProcessLookupError):
            # A vanished process or a zombie no longer has a cwd.
            continue
PY
  else
    # -b avoids blocking stat/readlink on unrelated network mounts on macOS.
    # NUL fields keep a different process's newline-bearing cwd unambiguous.
    set -o pipefail
    lsof -b -w -a -u "$UID" -d cwd -F0n | python3 -c '
import os
import sys
roots = tuple(map(os.fsencode, sys.argv[1:]))
for field in sys.stdin.buffer.read().split(b"\0"):
    field = field.lstrip(b"\n")
    if field.startswith(b"n"):
        path = field[1:]
        if any(path == root or path.startswith(root + b"/") for root in roots):
            sys.exit(1)
' "$@"
  fi
)

fm_test_cleanup() {
  local d cwd rc=0
  local -a roots=()
  [ "$FM_TEST_CLEANUP_DONE" -eq 0 ] || return 0
  fm_test_reap_watchers
  fm_test_reap_procevent_homes
  if [ -f "$FM_TEST_CLEANUP_REGISTRY" ]; then
    while IFS= read -r d; do
      fm_test_owns_registered_root "$d" || continue
      if fm_test_scratch_retained "$d" tmux; then
        rc=1
        continue
      fi
      roots+=("$d")
    done < "$FM_TEST_CLEANUP_REGISTRY"
  fi
  fm_test_reap_root_processes ${roots[@]+"${roots[@]}"} || rc=1
  # Use this shell's job table, including stopped jobs. A live child can use
  # scratch as its cwd without having the path in argv. Do not guess its group.
  fm_test_drain_fixture_jobs || rc=1
  # Leave owned scratch before scanning so this shell is not a match.
  # Preserve trailing newlines when comparing physical paths.
  if cwd=$(pwd -P && printf '.'); then
    cwd=${cwd%$'\n.'}
    for d in "$FM_TEST_REGISTRY_DIR" ${roots[@]+"${roots[@]}"}; do
      case "$cwd" in
        "$d"|"$d"/*) cd -P -- / || rc=1; break ;;
      esac
    done
  fi
  fm_test_scratch_has_no_users "$FM_TEST_REGISTRY_DIR" ${roots[@]+"${roots[@]}"} || rc=1
  if [ "$rc" -ne 0 ]; then
    fm_test_retain_registered_scratch
    return 1
  fi
  for d in "${FM_TEST_CLEANUP_DIRS[@]:-}" "${roots[@]+"${roots[@]}"}"; do
    fm_test_cleanup_scratch "$d" || rc=1
  done
  [ "$rc" -eq 0 ] && fm_test_cleanup_scratch "$FM_TEST_REGISTRY_DIR" || return 1
  FM_TEST_CLEANUP_DONE=1
}

fm_test_retain_registered_scratch() {
  local dir
  if [ -f "$FM_TEST_CLEANUP_REGISTRY" ]; then
    while IFS= read -r dir; do
      fm_test_owns_registered_root "$dir" || continue
      : > "$dir/.retain-scratch.fixture" || printf 'could not mark retained fixture: %s\n' "$dir" >&2
    done < "$FM_TEST_CLEANUP_REGISTRY"
  fi
  : > "$FM_TEST_REGISTRY_DIR/.retain-scratch.fixture" || printf 'could not mark retained registry\n' >&2
  if [ -n "${FM_TEST_RETAIN_MARKER:-}" ]; then
    : > "$FM_TEST_RETAIN_MARKER.$$.fixture" || printf 'could not publish fixture retention marker\n' >&2
  fi
  printf 'fixture teardown unverified; retaining scratch registered in %s\n' "$FM_TEST_CLEANUP_REGISTRY" >&2
}

fm_test_finalize() {
  local status=$1 teardown=${2:-0}
  trap '' HUP INT QUIT TERM
  if [ "$teardown" -ne 0 ]; then
    fm_test_retain_registered_scratch
    [ "$status" -ne 0 ] || status=1
  elif ! fm_test_cleanup; then
    [ "$status" -ne 0 ] || status=1
  fi
  exit "$status"
}

fm_test_register_scratch() {
  local root=$1
  printf '%s\n%s\n' "$$" "$FM_TEST_OWNER_IDENTITY" > "$root/.fm-test-fixture" &&
    printf '%s\n' "$root" >> "$FM_TEST_CLEANUP_REGISTRY"
}

fm_test_mkdir_scratch() (
  local root=$1 parent leaf=${1##*/}
  case "$root" in /*|[a-zA-Z]:/*) ;; *) return 2 ;; esac
  case "$leaf" in ''|.|..|*[[:cntrl:]]*) return 2 ;; esac
  parent=$(fm_test_validate_scratch_base "$ROOT" "${root%/*}/") || return "$?"
  root="${parent%/}/$leaf"
  fm_test_check_scratch_placement "$ROOT" "$root" || return "$?"
  trap '' HUP INT QUIT TERM
  mkdir -m 700 -- "$root" || return 1
  trap 'fm_test_remove_tree "$root"' EXIT
  fm_test_register_scratch "$root" || return 1
  trap - EXIT
)

fm_test_tmproot() (
  local prefix=${1:-fm-test} root='' tmp_base
  case "$prefix" in */*|*[[:cntrl:]]*) return 2 ;; esac
  tmp_base=$(fm_test_validate_scratch_base "$ROOT" "${TMPDIR:-/tmp}") || return "$?"
  trap '' HUP INT QUIT TERM
  trap '[ -z "$root" ] || fm_test_remove_tree "$root"' EXIT
  root=$(mktemp -d "${tmp_base%/}/${prefix}.XXXXXX") || return 1
  fm_test_register_scratch "$root" || return 1
  trap - EXIT
  printf '%s\n' "$root"
)

fm_test_allocate_scratch "${FM_TEST_TMPDIR%/}/.fm-test-registry.XXXXXX" || exit "$?"
FM_TEST_REGISTRY_DIR=$FM_TEST_SCRATCH
printf '%s\n%s\n' "$$" "$FM_TEST_OWNER_IDENTITY" > "$FM_TEST_REGISTRY_DIR/.fm-test-fixture" || exit 1
FM_TEST_CLEANUP_REGISTRY="$FM_TEST_REGISTRY_DIR/cleanup"
FM_TEST_PROCEVENT_REGISTRY="$FM_TEST_REGISTRY_DIR/procevent"
FM_TEST_WATCHER_REGISTRY="$FM_TEST_REGISTRY_DIR/watcher"
trap 'fm_test_finalize "$?"' EXIT

TREEHOUSE_ROOT=$(fm_test_tmproot fm-treehouse-pool)
export TREEHOUSE_ROOT

# fm_test_reap_orphans: best-effort sweep for registered roots left behind
# when a hard kill bypasses EXIT cleanup. It scans only the current suite's
# temp base, so it can miss fixtures allocated under a different TMPDIR.
# Only aged, owned .fm-test-fixture markers with a provably gone owner are
# eligible. An unreadable command line can prevent proving PID reuse.
# Retention markers and a failed process inventory block removal; see
# fm_test_scratch_has_no_users for the separate cwd check and its limits.
# See tests/fm-test-fixture-cleanup.test.sh for lifecycle regressions.
FM_TEST_ORPHAN_MAX_AGE_SECONDS=${FM_TEST_ORPHAN_MAX_AGE_SECONDS:-3600}

fm_test_fixture_start() {
  local LC_ALL=C identity=$1
  local proc_pattern='^((linux|proc)-starttime=[0-9]+) cmdline-hex=([0-9a-f]{2})+$'
  local ps_pattern='^((Mon|Tue|Wed|Thu|Fri|Sat|Sun) (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) [ ]?[0-9]{1,2} [0-9]{2}:[0-9]{2}:[0-9]{2} [0-9]{4}) [[:blank:]]*[^[:space:]]'
  if [[ "$identity" =~ $proc_pattern ]]; then
    printf 'proc %s\n' "${BASH_REMATCH[1]#*=}"
  elif [[ "$identity" =~ $ps_pattern ]]; then
    printf 'ps %s\n' "${BASH_REMATCH[1]}"
  else
    return 1
  fi
}

fm_test_reap_orphans() (
  local marker dir mtime now owner_pid owner_identity owner_start current_identity live_owner_start probe
  local -a roots=()
  unset GLOBIGNORE
  shopt -u failglob
  shopt -s dotglob nullglob
  now=$(date +%s)
  for marker in "$FM_TEST_TMPDIR"/*/.fm-test-fixture; do
    dir=${marker%/*}
    [ "$dir" != "$FM_TEST_REGISTRY_DIR" ] || continue
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ -O "$dir" ] || continue
    [ -f "$marker" ] && [ ! -L "$marker" ] && [ -O "$marker" ] || continue
    owner_pid=$(sed -n '1p' "$marker" 2>/dev/null) || continue
    [[ "$owner_pid" =~ ^[1-9][0-9]{0,9}$ ]] && [ "$owner_pid" -le 2147483647 ] || continue
    owner_identity=$(sed -n '2,$p' "$marker" 2>/dev/null) || continue
    owner_start=$(fm_test_fixture_start "$owner_identity") || continue
    if current_identity=$(fm_test_pid_identity "$owner_pid" 2>/dev/null); then
      live_owner_start=$(fm_test_fixture_start "$current_identity") || continue
      [ "${owner_start%% *}" = "${live_owner_start%% *}" ] && [ "$owner_start" != "$live_owner_start" ] || continue
    else
      if probe=$(LC_ALL=C kill -0 "$owner_pid" 2>&1); then continue; fi
      case "$probe" in *'No such process') ;; *) continue ;; esac
    fi
    mtime=$(stat -c %Y "$marker" 2>/dev/null || stat -f %m "$marker" 2>/dev/null) || continue
    [ $((now - mtime)) -ge "$FM_TEST_ORPHAN_MAX_AGE_SECONDS" ] || continue
    fm_test_scratch_retained "$dir" && continue
    roots+=("$dir")
  done
  fm_test_reap_root_processes ${roots[@]+"${roots[@]}"} || return 0
  for dir in ${roots[@]+"${roots[@]}"}; do
    fm_test_scratch_has_no_users "$dir" && fm_test_remove_tree "$dir"
  done
  return 0
)

# A parent coordinator can reap once before it starts isolated child sections.
# Those children use their own EXIT cleanup and must not spend their bounded
# execution window repeating the same global stale-fixture scan.
if [ "${FM_TEST_SKIP_ORPHAN_REAP:-0}" != 1 ]; then
  fm_test_reap_orphans
fi

# --- live-capability gate ---------------------------------------------------
#
# fm_live_gate <policy> <vars> [tool ...]
#
# The single gate every live-harness guard opens with, so "can this host run
# this guard for real, and should it?" is decided in one place instead of in
# two dozen hand-rolled env checks. It returns 0 when the guard should run, and
# otherwise ends the script with one runner-readable line:
#
#   skip: live: <tool> absent                 this host cannot run the guard
#   skip: live: disabled by <VAR>=0           an explicit local opt-out
#   skip: live: opt-in; set <VAR>=1 to run    a guard that spends model tokens
#
# <policy> is default-on for a guard that spends no model tokens, so it runs
# wherever its tools are installed - notably on the machine the product and its
# validation actually run on - and opt-in for a guard that submits prompts,
# which stays deliberate. <vars> is the guard's own control variable, or a
# comma-separated list when a guard has more than one entry point.
#
# Setting any of those variables to 1 (or FM_LIVE=1, for every guard at once)
# both turns the guard on and makes an absent tool a hard failure rather than a
# skip, which is how "run it after a harness upgrade" keeps proving the guard
# actually ran. Setting one to 0 (or FM_LIVE=0) turns it off; a guard's own
# variable wins over FM_LIVE.
#
# Sourcing this library also exports FM_GATE_REFUSE_BYPASS=1, which is what
# lets a live guard drive the real fm-spawn/fm-send/fm-teardown from inside a
# no-mistakes gate worktree instead of being refused by
# bin/fm-gate-refuse-lib.sh.
#
# Every path that lets a live run proceed also exports DISABLE_AUTOUPDATER=1,
# so a live harness invocation never lets Claude Code's auto-updater rewrite
# the installed binary out from under the host.

fm_live_gate() {
  local policy=$1 vars=$2
  shift 2
  local var value rest primary requested=0 disabled_by='' tool
  local -a var_list=()

  case "$policy" in
    default-on | opt-in) ;;
    *) fail "fm_live_gate: unknown policy '$policy' (expected default-on or opt-in)" ;;
  esac

  rest=$vars
  while [ -n "$rest" ]; do
    var=${rest%%,*}
    if [ "$var" = "$rest" ]; then
      rest=''
    else
      rest=${rest#*,}
    fi
    [ -n "$var" ] && var_list+=("$var")
  done
  [ "${#var_list[@]}" -gt 0 ] || fail "fm_live_gate: at least one control variable is required"
  primary=${var_list[0]}

  for var in "${var_list[@]}"; do
    value=${!var:-}
    case "$value" in
      1) requested=1 ;;
      0) [ -n "$disabled_by" ] || disabled_by=$var ;;
    esac
  done

  if [ "$requested" -eq 0 ]; then
    if [ -n "$disabled_by" ]; then
      printf 'skip: live: disabled by %s=0\n' "$disabled_by"
      exit 0
    fi
    case "${FM_LIVE:-}" in
      0)
        printf 'skip: live: disabled by FM_LIVE=0\n'
        exit 0
        ;;
      1) requested=1 ;;
      *)
        if [ "$policy" = opt-in ]; then
          printf 'skip: live: opt-in; set %s=1 to run\n' "$primary"
          exit 0
        fi
        ;;
    esac
  fi

  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 && continue
    if [ "$requested" -eq 1 ]; then
      printf 'not ok - %s was requested but %s is not installed\n' "$primary" "$tool" >&2
      exit 1
    fi
    printf 'skip: live: %s absent\n' "$tool"
    exit 0
  done

  export DISABLE_AUTOUPDATER=1
  return 0
}

# fm_tmux_isolation_gate [<tmux-tmp-base>...] is the gate a test opens with
# before it starts, kills, or cleans up a tmux server of its own. tmux resolves
# its socket under TMUX_TMPDIR only while that directory exists and otherwise
# silently falls back to /tmp, so one wrong tmux call reaches the user's own
# server. The test runs only when no live tmux server answers on any socket in
# <base>/tmux-<uid> for each base (default: /tmp, plus TMUX_TMPDIR when set),
# which holds under a private /tmp such as
#   unshare -Urm sh -c 'mount -t tmpfs tmpfs /tmp && exec bin/fm-test-run.sh <test>'
# and on a disposable CI runner. Each probe is bounded by
# FM_TMUX_ISOLATION_PROBE_SECONDS (default 5): a server that does not answer
# in time, stopped or stuck, counts as live. Otherwise it ends the script with
#   skip: tmux isolation: <why>; <how to run it>
fm_tmux_isolation_gate() {
  local base socket probe rc why='' seconds=${FM_TMUX_ISOLATION_PROBE_SECONDS:-5}
  local -a bases=("$@")
  case $seconds in '' | *[!0-9]* | 0) seconds=5 ;; esac
  # shellcheck source=bin/fm-timeout-lib.sh
  declare -F fm_run_timed >/dev/null || . "$(dirname "${BASH_SOURCE[0]}")/../bin/fm-timeout-lib.sh"
  if [ "${#bases[@]}" -eq 0 ]; then
    bases=(/tmp)
    [ -z "${TMUX_TMPDIR:-}" ] || bases+=("$TMUX_TMPDIR")
  fi
  for base in "${bases[@]}"; do
    for socket in "${base%/}/tmux-$(id -u)"/*; do
      [ -S "$socket" ] || continue
      probe=$(fm_run_timed "$seconds" env -u TMUX tmux -S "$socket" list-sessions 2>&1 >/dev/null)
      rc=$?
      if fm_timed_out "$rc"; then
        why="the tmux server on $socket did not answer within ${seconds}s"
      elif [ "$rc" -eq 0 ] || [ "${probe#*no server running}" = "$probe" ]; then
        why="a live tmux server answers on $socket"
      else
        continue
      fi
      break 2
    done
  done
  [ -n "$why" ] || return 0
  printf 'skip: tmux isolation: %s; run under a private /tmp (unshare -Urm sh -c '"'"'mount -t tmpfs tmpfs /tmp && exec bin/fm-test-run.sh <test>'"'"')\n' "$why"
  exit 0
}

# --- fakebin / PATH shims ---------------------------------------------------
#
# fm_fakebin <dir> creates <dir>/fakebin and echoes it; prepend it to PATH to
# shadow real tools with stubs. fm_fake_exit0 drops trivial exit-0 stubs for the
# named tools into a fakebin dir. fm_fake_crash_injector drops the shim a fake
# uses to crash the process under test deterministically. fm_fake_version_tool
# drops a stub for a tool whose installed version bootstrap gates, so a fixture
# cannot be reported as an unparseable build simply for answering `--version`
# with nothing.

fm_fakebin() {
  local dir=$1 fakebin="$1/fakebin"
  mkdir -p "$fakebin"
  printf '%s\n' "$fakebin"
}

# fm_fake_gnu_stat <fakebin>
# Drops a `stat` that answers GNU `-c FORMAT` on a BSD host. A fixture that fakes
# a non-Darwin uname steers product mtime readers to GNU `stat -c`, which BSD
# stat rejects; on a GNU host the shim simply runs the real stat.
fm_fake_gnu_stat() {
  local fakebin=$1 real
  real=$(command -v stat) || return 1
  cat > "$fakebin/stat" <<SH
#!/usr/bin/env bash
real='$real'
SH
  cat >> "$fakebin/stat" <<'SH'
"$real" -c %Y / >/dev/null 2>&1 && exec "$real" "$@"
args=()
while [ "$#" -gt 0 ]; do
  if [ "$1" = -c ] && [ "$#" -ge 2 ]; then
    gnu=$2 bsd= i=0
    while [ "$i" -lt "${#gnu}" ]; do
      c=${gnu:i:1}
      if [ "$c" = % ]; then
        i=$((i + 1))
        case ${gnu:i:1} in
          Y) bsd+=%m ;; s) bsd+=%z ;;
          d) bsd+=%d ;; i) bsd+=%i ;;
          *) printf 'unsupported stat specifier: %%%s\n' "${gnu:i:1}" >&2; exit 1 ;;
        esac
      else
        bsd+=$c
      fi
      i=$((i + 1))
    done
    args+=(-f "$bsd")
    shift 2
  else
    args+=("$1")
    shift
  fi
done
exec "$real" "${args[@]}"
SH
  chmod +x "$fakebin/stat"
}

fm_fake_exit0() {
  local fakebin=$1 tool
  shift
  for tool in "$@"; do
    cat > "$fakebin/$tool" <<'SH'
#!/usr/bin/env bash
exit 0
SH
    chmod +x "$fakebin/$tool"
  done
}

# fm_fake_crash_injector <fakebin>
# Drops an `fm-crash-inject <pid>` shim that a PATH fake calls to simulate a
# hard crash of the process under test. It SIGKILLs <pid> and then returns only
# once that process is observably gone, so the fake never resumes work while its
# victim could still be running. Sleeping a fixed interval instead makes the
# injection a wall-clock bet that a loaded host loses: the fake wakes up and
# completes the very operation the case needs left unfinished. Exits non-zero
# with a diagnostic if the target outlives the signal, so a broken injection
# fails loudly rather than silently changing what the case measures.
fm_fake_crash_injector() {
  local fakebin=$1
  cat > "$fakebin/fm-crash-inject" <<'SH'
#!/usr/bin/env bash
set -u
target=${1:?fm-crash-inject: <pid> required}
case "$target" in
  ''|*[!0-9]*)
    echo "fm-crash-inject: '$target' is not a pid" >&2
    exit 1
    ;;
esac
kill -KILL "$target" 2>/dev/null || true
waited=0
while [ "$waited" -lt 600 ]; do
  case "$(ps -o state= -p "$target" 2>/dev/null | tr -d '[:space:]')" in
    ''|Z*) exit 0 ;;
  esac
  waited=$((waited + 1))
  sleep 0.05
done
echo "fm-crash-inject: pid $target still running 30s after SIGKILL" >&2
exit 1
SH
  chmod +x "$fakebin/fm-crash-inject"
}

# fm_fake_blind_ancestry <fakebin>
# Blind the parent-chain walks: a query of the FIELD-FIRST per-pid form those walks
# use - `ps -o comm=|args=|ppid= -p <pid>`, the shape in bin/fm-harness.sh,
# bin/fm-session-lock-lib.sh, bin/fm-sessionstart-nudge.sh and bin/fm-backend.sh's
# cmux ancestor detection - reports a bash ancestor terminating at pid 1, so ancestry
# proves nothing and the marker a case sets is the only evidence left. A case that pins
# its harness with a marker (CLAUDECODE=1 and friends) needs this, because a structural
# ancestor of a DIFFERENT harness outranks a marker - without it, the harness the SUITE
# was launched from decides the verdict.
# Every other ps query reaches the real ps untouched, and the pid-first form is
# deliberately among them: bin/fm-tmux-lib.sh and bin/backends/tmux.sh read pane and
# cursor identity with `ps -p <pid> -o args=`, so intercepting that shape too would make
# a pane assertion under a PATH-wide blind read `bash` and reject every cursor pane.
fm_fake_blind_ancestry() {
  local fakebin=$1 real_ps
  real_ps=$(command -v ps) || return 1
  cat > "$fakebin/ps" <<SH
#!/usr/bin/env bash
case "\$*" in
  '-o comm= -p '*) printf '%s\n' bash ;;
  '-o args= -p '*) printf '%s\n' bash ;;
  '-o ppid= -p '*) printf '%s\n' 1 ;;
  *) exec "$real_ps" "\$@" ;;
esac
SH
  chmod +x "$fakebin/ps"
}

# fm_fake_version_tool <fakebin> <tool> <override-env-var> <default-version>
# The stub answers `--version` with <override-env-var> when that variable is set
# and non-empty, and with <default-version> otherwise; every other invocation
# exits 0. A case that needs to drive a version floor exports the variable.
fm_fake_version_tool() {
  local fakebin=$1 tool=$2 override=$3 default=$4
  cat > "$fakebin/$tool" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = --version ]; then
  printf '%s\n' "\${$override:-$default}"
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/$tool"
}

# fm_fake_claude_outside_read_gate <fakebin>
# Drops a claude stub that models the 2.1.257 outside-read gate instead of
# answering like a generic exit-0 tool: it resolves its own cwd and every
# --add-dir argument to real paths, then fails with "would prompt" unless each
# required Firstmate channel path lies within one of them - the launch record
# its own doorbell argument names, plus every path listed one per line in the
# file FM_FAKE_CLAUDE_REQUIREMENTS names (absent file or unset var: doorbell
# record only). Paths need not exist; a nonexistent leaf resolves through its
# parent so a lazily created channel dir is still checked. Evaluating the
# captured launch command under this binary exercises the real spawn output
# the way Claude Code's working-directory check would consume it.
fm_fake_claude_outside_read_gate() {
  local fakebin=$1
  cat > "$fakebin/claude" <<'SH'
#!/usr/bin/env bash
set -u
cwd=$(pwd -P) || exit 3
allowed=$cwd
argv=("$@")
last=${argv[$((${#argv[@]} - 1))]:-}
for ((i = 0; i < ${#argv[@]}; i++)); do
  if [ "${argv[$i]}" = --add-dir ]; then
    d=${argv[$((i + 1))]:-}
    [ -n "$d" ] || { echo "fake-claude: --add-dir with no value" >&2; exit 3; }
    r=$(cd "$d" 2>/dev/null && pwd -P) || r=$d
    allowed="$allowed
$r"
    i=$((i + 1))
  fi
done
resolve_target() {  # <path> -> real path even when the leaf does not exist yet
  local p=$1
  if [ -d "$p" ]; then
    (cd "$p" && pwd -P)
  elif pdir=$(cd "$(dirname "$p")" 2>/dev/null && pwd -P); then
    printf '%s/%s\n' "$pdir" "$(basename "$p")"
  else
    return 1
  fi
}
covered() {  # <path>
  local want dir
  want=$(resolve_target "$1") || return 1
  while IFS= read -r dir; do
    case "$want/" in "$dir/"*) return 0 ;; esac
  done <<EOF2
$allowed
EOF2
  return 1
}
failures=
record=$(printf '%s' "$last" | sed -n "s/.*: Firstmate operational input waiting: read '\([^']*\)'.*/\1/p")
while IFS= read -r need; do
  [ -n "$need" ] || continue
  covered "$need" || failures="$failures$need
"
done <<EOF3
$record
$(cat "${FM_FAKE_CLAUDE_REQUIREMENTS:-/dev/null}" 2>/dev/null)
EOF3
if [ -n "$failures" ]; then
  printf 'fake-claude: would prompt outside working directories on:\n%s' "$failures" >&2
  exit 42
fi
exit 0
SH
  chmod +x "$fakebin/claude"
}

# fm_eval_launch <launch-command> <pane-path> <fakebin> [VAR=val ...]
# Runs a captured launch command the way the destination pane would: from the
# pane's cwd with the fakebin on PATH and any extra environment assignments.
# The command is text the suite already received from the spawn, so bash -c
# reproduces the pane's shell read of it.
fm_eval_launch() {
  local launch=$1 pane=$2 fakebin=$3
  shift 3
  (cd "$pane" && env "$@" PATH="$fakebin:${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}" bash -c "$launch")
}

# --- agent-named process stand-ins ------------------------------------------
#
# fm_agent_standin <dir> echoes the path of a long-running native executable
# that a liveness case symlinks under a harness name (`ln -s "$standin"
# "$bin/pi"`), so the kernel records the harness name as the process identity
# while a real process runs. Symlink it, never copy it: a copied platform binary
# fails code-signing validation and is killed on macOS arm64.
#
# The target must not dispatch on its own invoked name. A multicall coreutils
# (uutils, the Ubuntu 26.04 default, or busybox) resolves the applet from that
# name: a host `sleep` invoked through a symlink named `pi` refuses or runs the
# wrong applet and exits at once, so the agent-named process never exists. The
# helper compiles a dedicated spinner when a C compiler exists, falls back to the
# host `sleep` only when it demonstrably survives a foreign name, and otherwise
# returns nonzero so the caller can skip with a reason rather than fail.
# fm_agent_standin_alive <path> is that survival check: it starts <path> and
# succeeds only if it is still running a moment later.
fm_agent_standin_alive() {  # <path>
  local pid
  "$1" 60 >/dev/null 2>&1 &
  pid=$!
  sleep 0.2
  kill -0 "$pid" 2>/dev/null || { wait "$pid" 2>/dev/null; return 1; }
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

fm_agent_standin() {  # <dir> -> echoes the stand-in path; nonzero when none survives a foreign name
  local dir=$1 cc_bin sleep_bin
  mkdir -p "$dir" || return 1
  cc_bin=$(command -v cc 2>/dev/null || command -v gcc 2>/dev/null || true)
  if [ -n "$cc_bin" ] &&
    printf '%s\n' '#include <unistd.h>' 'int main(void){int i;for(i=0;i<600;i++)sleep(1);return 0;}' > "$dir/standin.c" &&
    "$cc_bin" -o "$dir/standin" "$dir/standin.c" 2>/dev/null &&
    fm_agent_standin_alive "$dir/standin"; then
    printf '%s\n' "$dir/standin"
    return 0
  fi
  rm -f "$dir/standin"
  sleep_bin=$(command -v sleep) || return 1
  ln -s "$sleep_bin" "$dir/standin" 2>/dev/null || return 1
  if ! fm_agent_standin_alive "$dir/standin"; then
    rm -f "$dir/standin"
    return 1
  fi
  printf '%s\n' "$dir/standin"
}

# --- portable file timestamps -----------------------------------------------

# fm_touch_epoch <epoch> <path> [path...]: set each path's modification time to
# an absolute epoch second on every supported host.
#
# There is no portable touch(1) flag that takes an epoch: `touch -d @<epoch>` is
# a GNU extension and BSD touch rejects it outright ("out of range or illegal
# time specification"), leaving the file at its current mtime. A test that wants
# a beacon aged 700 seconds then silently measures a brand-new one.
# `touch -t [[CC]YY]MMDDhhmm[.SS]` is POSIX and both accept it, so the only
# host-specific step left is turning the epoch into that stamp, and date(1)
# spells that two incompatible ways. Probe them in this order: GNU date rejects
# `-r <seconds>` (its -r takes a file), while BSD date rejects `-d` as an
# illegal option, so whichever runs is the one that understood the request.
# TZ is pinned to UTC for date and touch so repeated DST hours stay unambiguous.
fm_touch_epoch() {
  local epoch=$1 stamp
  shift
  stamp=$(TZ=UTC0 date -d "@$epoch" +%Y%m%d%H%M.%S 2>/dev/null) \
    || stamp=$(TZ=UTC0 date -r "$epoch" +%Y%m%d%H%M.%S 2>/dev/null) \
    || fail "fm_touch_epoch: date(1) accepted neither -d @<epoch> nor -r <epoch>"
  TZ=UTC0 touch -t "$stamp" "$@" \
    || fail "fm_touch_epoch: touch -t $stamp failed for $*"
}

# --- deterministic git identity and fixtures --------------------------------

# fm_git_identity [name] [email]: export a fixed author/committer identity so
# fixture commits never depend on the host git config.
fm_git_identity() {
  export GIT_AUTHOR_NAME=${1:-fmtest} GIT_AUTHOR_EMAIL=${2:-fmtest@example.invalid}
  export GIT_COMMITTER_NAME=$GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL=$GIT_AUTHOR_EMAIL
}

# fm_git_init_commit <dir>: create a git repo at <dir> with a README and one
# commit. Uses an inline identity so it works whether or not fm_git_identity was
# called. The initial branch is pinned rather than inherited from
# init.defaultBranch, so a fixture that names main resolves the same on a
# developer machine and on a runner that still defaults to master.
fm_git_init_commit() {
  local dir=$1
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  printf '# %s\n' "$(basename "$dir")" > "$dir/README.md"
  git -C "$dir" add README.md
  git -C "$dir" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm initial
}

# fm_git_add_origin <repo> <bare>: clone <repo> bare into <bare> and register it
# as <repo>'s origin via a file:// URL (so later clones resolve an absolute path).
fm_git_add_origin() {
  local repo=$1 remote=$2 remote_abs
  git clone --quiet --bare "$repo" "$remote"
  remote_abs=$(cd "$remote" && pwd)
  git -C "$repo" remote add origin "file://$remote_abs"
}

# fm_git_worktree <repo> <worktree> <branch>: initialize <repo> with one commit
# and a local bare origin, then add a worktree on a fresh branch.
fm_git_worktree() {
  local repo=$1 worktree=$2 branch=$3
  fm_git_init_commit "$repo"
  fm_git_add_origin "$repo" "$repo.origin.git"
  git -C "$repo" worktree add --quiet -b "$branch" "$worktree"
}

# --- state/<id>.meta writers ------------------------------------------------

# fm_write_meta <file> <key=val> ...: write the given key=val lines to a meta
# file (truncating any prior content).
fm_write_meta() {
  local file=$1 kv
  shift
  : > "$file"
  for kv in "$@"; do
    printf '%s\n' "$kv" >> "$file"
  done
}

# fm_write_secondmate_meta <file> <home> [window] [projects] [harness]: write the
# standard kind=secondmate meta block used across the secondmate suites. Window
# defaults to firstmate:fm-<id>, projects defaults to alpha, and harness defaults
# to echo to match the common case.
fm_write_secondmate_meta() {
  local file=$1 home=$2 id window projects=${4:-alpha} harness=${5:-echo}
  id=$(basename "$file" .meta)
  window=${3:-firstmate:fm-$id}
  fm_write_meta "$file" \
    "window=$window" \
    "endpoint_task_id=$id" \
    "worktree=$home" \
    "project=$home" \
    "harness=$harness" \
    "kind=secondmate" \
    "mode=secondmate" \
    "yolo=off" \
    "home=$home" \
    "projects=$projects"
}

# --- common assertions ------------------------------------------------------

# assert_equals <expected> <actual> <msg>
assert_equals() {
  [ "$1" = "$2" ] || fail "$3 (expected '$1', got '$2')"
}

# assert_not_equals <unexpected> <actual> <msg>
assert_not_equals() {
  [ "$1" != "$2" ] || fail "$3 (unexpectedly got '$1')"
}

# assert_contains <haystack> <needle> <msg>
assert_contains() {
  case "$1" in
    *"$2"*) : ;;
    *) fail "$3 (missing: '$2')"$'\n'"--- output ---"$'\n'"$1" ;;
  esac
}

# assert_not_contains <haystack> <needle> <msg>
assert_not_contains() {
  case "$1" in
    *"$2"*) fail "$3 (unexpected: '$2')"$'\n'"--- output ---"$'\n'"$1" ;;
    *) : ;;
  esac
}

# expect_code <expected> <actual> <label>
expect_code() {
  local expected=$1 actual=$2 label=$3
  [ "$actual" = "$expected" ] || fail "$label: expected exit $expected, got $actual"
}

# assert_grep <pattern> <file> <msg>: fixed-string grep must match in <file>.
# `--` guards patterns that begin with '-' (e.g. backlog/registry lines).
assert_grep() {
  grep -F -- "$1" "$2" >/dev/null || fail "$3"
}

# assert_no_grep <pattern> <file> <msg>: fixed-string grep must NOT match.
assert_no_grep() {
  ! grep -F -- "$1" "$2" >/dev/null || fail "$3"
}

# assert_no_regex <pattern> <file> <msg>: extended-regex must NOT match.
# assert_*_grep are fixed-string, so an anchored pattern given to them searches
# for a literal caret and can never match - an absence assertion written that
# way passes no matter what the file holds. Use this for any anchored absence.
assert_no_regex() {
  local status=0
  grep -E -- "$1" "$2" >/dev/null || status=$?
  [ "$status" -eq 1 ] || fail "$3 (grep status: $status)"
}

# assert_absent <path> <msg>: path must not exist.
assert_absent() {
  [ ! -e "$1" ] || fail "$2"
}

# assert_present <path> <msg>: path must exist.
assert_present() {
  [ -e "$1" ] || fail "$2"
}

# fm_test_base_path_sans <base_path> <tool...>: returns the path to a single
# curated directory that resolves every tool <base_path> would have resolved,
# except the named ones. Some hosts have real system binaries (node, orca,
# ...) sitting in BASE_PATH; a fixture that simulates a tool as missing by
# omitting it from fakebin still falls through to that host binary via
# BASE_PATH, silently defeating the simulation. Dropping whole directories
# out of BASE_PATH is not a safe fix: on a usr-merged host /bin, /sbin, and
# /usr/sbin are symlinks that collapse to the same directory as /usr/bin, so
# dropping any one of them because it resolves the excluded tool drops every
# other tool a test still needs (git, awk, sed, ...) too. Building a curated
# directory instead hides only the named tool(s). Use only at the specific
# assertions that simulate a tool as absent - every other case keeps using
# bare BASE_PATH.
fm_test_base_path_sans() {
  local base_path=$1 dir src entry name tool skip
  shift
  local tools=("$@")
  dir=$(fm_test_tmproot fm-base-path-sans) || return 1
  local dirs
  IFS=: read -ra dirs <<< "$base_path"
  for src in "${dirs[@]}"; do
    [ -d "$src" ] || continue
    for entry in "$src"/*; do
      [ -e "$entry" ] || [ -L "$entry" ] || continue
      name=${entry##*/}
      [ -e "$dir/$name" ] && continue
      skip=0
      for tool in "${tools[@]}"; do
        if [ "$name" = "$tool" ]; then
          skip=1
          break
        fi
      done
      [ "$skip" -eq 1 ] && continue
      ln -s "$entry" "$dir/$name" 2>/dev/null || true
    done
  done
  printf '%s\n' "$dir"
}
