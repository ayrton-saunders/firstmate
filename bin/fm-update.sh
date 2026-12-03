#!/usr/bin/env bash
# Prepare isolated upstream integration or consume origin for the fleet.
#
# Mechanical half of the /updatefirstmate skill. Consumption fast-forwards the
# firstmate repo's default branch from origin, then fast-forwards every
# registered secondmate home.
# Consumption is FAST-FORWARD ONLY: never force, merge or stash.
# Isolated upstream preparation stages the merge for the caller to test and commit.
#
# Self-update source. The optional local, gitignored, not-inherited
# $FM_HOME/config/self-update-source replaces origin as the source for this
# command's no-argument mode ONLY. Explicit --consume-origin ignores this file
# and preserves each secondmate's own origin. It holds one line,
# "<remote> <branch>", naming a remote that
# already exists in this repository and a branch on it (for example a fork
# branch carrying unmerged fixes on top of upstream). When it is present:
#   - the primary fetches exactly that branch into refs/remotes/<remote>/<branch>
#     and fast-forwards to it under the same guards as the origin path;
#   - local secondmates advance to the primary's resulting default-branch commit
#     (the same commit the startup secondmate sync follows), importing it from
#     the primary first when a standalone clone lacks it;
#   - a remote secondmate is unchanged: its host runs its own copy of this
#     command, which reads the config of that host's code root, so a remote
#     home follows the source only when that code root has the same file.
# Absent, behaviour is exactly the origin path. A present but unreadable or
# malformed file, an unknown remote, or an invalid branch name stops the whole
# update before anything moves; it never falls back to origin. Nothing else
# reads the file: worker spawns, review diffs, the cleanup landed-work test,
# lint, and default-branch detection keep using origin. The fast-forward-only
# guards still apply, so the named branch must only ever move forward.
#
# Local homes are treehouse worktrees or standalone clones; remote routes update
# their configured code root on that host and then fast-forward the persistent
# home to that root, exactly like fm-fleet-sync.sh.
# A secondmate divergence whose complete local tree result is already present at
# the target is reconciled with reset --keep; every other unsafe target is
# skipped and reported, with divergence recorded durably by fm-ff-lib.sh.
# A tracked-files update never touches the gitignored operational
# dirs (data/, state/, config/, projects/, .no-mistakes/), so a secondmate's
# in-flight work is never disrupted. Worktrees of this repo share one object
# store, so a single fetch refreshes them all; standalone-clone homes are
# fetched on their own. Secondmate homes are leased at a detached HEAD on the
# default branch, so a fast-forward there advances HEAD only and never touches
# any other worktree's checkout or the shared `main` branch.
#
# The fast-forward mechanics live in bin/fm-ff-lib.sh (base_mode "origin" here);
# the same library drives local and remote parent-targeted secondmate sync, so
# there is one ff implementation, not several.
#
# It does NOT re-read AGENTS.md or nudge secondmates itself - those are LLM /
# tmux actions the skill performs. The script's job is the safe git mechanics
# plus a parseable summary telling the caller what to do next:
#   - one status line per target (updated/already current/skipped)
#   - reread-firstmate: yes|no (on a successful pinned consumption, yes if
#     AGENTS.md or CLAUDE.md changed or the changes are unknown; no-argument
#     mode retains its broader instruction-surface check)
#   - primary-restart: no|launch-resources-changed|activation-unproved|pending
#     (successful pinned consumption only; no means no restart indicated by
#     the classified paths and handover record. The classifier does not check
#     changes to always-loaded skill descriptions as a separate launch input;
#     restart the primary when those change to refresh its trigger index.)
#   - restart-secondmates: fm-<id>...|none (every live secondmate this pass left
#     on its own update target - advanced OR already there - whose recorded
#     runtime can prove a restart)
#   - nudge-secondmates: fm-<id>...|none (the residual: live secondmates settled
#     on their targets whose runtime CANNOT prove a restart, so the older
#     re-read steer is all that is honest for them)
#
# The skill owns writing and completing $FM_HOME/state/update-handover, with
# the first line `primary-restart: pending` or `primary-restart: complete`.
# Consumption only reads that record; an existing record without a readable
# completion line cannot clear the outstanding restart.
#
# The two secondmate sets are disjoint, and restart is UNCONDITIONAL on a successful update
# of that home. It is deliberately not gated on the git diff: replacing the agent
# is the only thing that re-resolves the launch-time wiring - turn-end hooks,
# harness flags, per-harness feature switches - which a running agent froze when
# it started and which no changed_instr list describes. An unchanged tracked
# surface therefore is NOT evidence that the running agent is already on the
# current behavior, so an ALREADY-CURRENT home restarts too.
#
# Only two things keep a live mate out of the restart set, and neither is papered
# over as a reload:
#   - its home was SKIPPED (dirty, uniquely diverged, offline, unsafe). It is not
#     on the new bytes, nothing here forces, stashes, or discards it, and it gets
#     no action at all. A divergence remains in the durable reconciliation record
#     that this or a later bootstrap/update pass surfaces.
#   - its runtime cannot prove the old agent stopped and a replacement came up
#     (bin/fm-secondmate-restart-lib.sh owns that test), so it falls to the
#     honest re-read steer and is reported as a nudge, never as a reload.
# A positively dead or missing endpoint has no agent to replace and is left to
# the ordinary startup recovery.
#
# A fast-forward that lands changes bytes under bin/ in place, which desyncs
# the trust binding of any locally armed fm-procevent-when watch whose action
# executable lives in the updated repo; left alone, the watch's next fire
# would be wrongly refused. After each home's own update (primary and every
# local secondmate), this script best-effort runs that home's own
# fm-procevent-when.sh rebind-all to republish those bindings against the new
# bytes; a failure there is swallowed rather than failing the update.
#
# Usage: fm-update.sh [--help | --consume-origin <full-sha>]
#        fm-update.sh --prepare-upstream <fork-url> <fork-default> <O> <canonical-url> <canonical-default> <U> <task-record-dir>
# No arguments retain the origin-only, best-effort fleet update contract.
# Pinned consumption refuses before secondmates/actions on any primary skip.
# Preparation requires an already-dispatched linked worktree on a task branch,
# matching origin/canonical URLs and advertised defaults/heads, full history and
# clean state. It stages a true merge without committing it, so the caller can
# resolve conflicts and test before committing. It does not publish, move active
# homes or run tests. Supply a new private task-record directory outside the
# copy; it retains identity and the original conflicted-path list (empty for a
# clean preparation). A retry after committing only inspects the retained result.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
SECONDMATES_MD="$FM_HOME/data/secondmates.md"
# shellcheck source=bin/fm-ff-lib.sh
. "$SCRIPT_DIR/fm-ff-lib.sh"
# shellcheck source=bin/fm-secondmate-restart-lib.sh
. "$SCRIPT_DIR/fm-secondmate-restart-lib.sh"

usage() {
  printf '%s\n' \
    'usage: fm-update.sh [--consume-origin <full-sha>]' \
    '       fm-update.sh --prepare-upstream <fork-url> <fork-default> <O> <canonical-url> <canonical-default> <U> <task-record-dir>' \
    'Pinned consumption reports reread-firstmate and primary-restart; see the script header.' >&2
}

update_refuse() { printf 'update refused: %s\n' "$*" >&2; exit 1; }
update_sha() { [[ "$1" =~ ^[0-9a-f]{40}$ ]]; }
update_full_history() {
  [ "$(git -C "$FM_ROOT" rev-parse --is-shallow-repository)" = false ] || update_refuse 'shallow or unknown ancestry'
}
update_no_operation() {
  local operation
  for operation in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply sequencer BISECT_LOG; do
    [ ! -e "$(git -C "$FM_ROOT" rev-parse --path-format=absolute --git-path "$operation")" ] || update_refuse 'active Git operation; preserve and inspect it'
  done
}
update_clean() {
  [ -z "$(git -C "$FM_ROOT" status --porcelain --untracked-files=all)" ] || update_refuse 'dirty working tree; preserve it'
  update_no_operation
  update_full_history
}
update_source_url() {
  # Explicit HTTPS identities only; absolute local bare repositories are useful
  # for offline operation/tests. Never accept credentials, query strings or SSH
  # configuration aliases whose actual identity cannot be compared here.
  case "$1" in
    https://github.com/*)
      [[ "$1" =~ ^https://github.com/[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+(\.git)?$ ]] || return 1 ;;
    /*) [ -d "$1" ] && [ "$(git -C "$1" rev-parse --is-bare-repository 2>/dev/null)" = true ] || return 1 ;;
    *) return 1 ;;
  esac
}
update_observed() { # <url> <default> <expected>
  local listing
  listing=$(git ls-remote --symref "$1" HEAD "refs/heads/$2" 2>/dev/null) || update_refuse 'source observation unavailable'
  printf '%s\n' "$listing" | grep -Fx "$(printf 'ref: refs/heads/%s\tHEAD' "$2")" >/dev/null || update_refuse 'unexpected advertised default branch'
  printf '%s\n' "$listing" | grep -Fx "$(printf '%s\trefs/heads/%s' "$3" "$2")" >/dev/null || update_refuse 'source moved; reclassify in a new authorized attempt'
}
update_fetch() {
  git -C "$FM_ROOT" fetch --quiet --no-tags --no-write-fetch-head "$1" "$2" 2>/dev/null || update_refuse 'cannot acquire exact source object'
}
prepare_upstream() {
  [ "$#" -eq 7 ] || { usage; exit 2; }
  local fork_url=$1 fork_default=$2 o=$3 upstream_url=$4 upstream_default=$5 u=$6 record=$7
  local root branch common gitdir identity classification='' retained paths
  if ! { update_source_url "$fork_url" && update_source_url "$upstream_url"; }; then update_refuse 'unsupported or malformed source identity'; fi
  [ "$fork_url" != "$upstream_url" ] || update_refuse 'fork and canonical sources must be distinct'
  if ! { update_sha "$o" && update_sha "$u"; }; then update_refuse 'source heads must be full commit SHAs'; fi
  if ! { git check-ref-format "refs/heads/$fork_default" && git check-ref-format "refs/heads/$upstream_default"; }; then update_refuse 'invalid default branch'; fi
  root=$(resolved_existing_dir "$FM_ROOT") || update_refuse 'missing isolated copy'
  gitdir=$(git -C "$root" rev-parse --absolute-git-dir)
  common=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)
  [ "$gitdir" != "$common" ] || update_refuse 'preparation requires the dispatched linked isolated copy, never the primary'
  branch=$(git -C "$root" symbolic-ref --short HEAD) || update_refuse 'detached preparation branch'
  [ "$branch" != "$fork_default" ] && [ "$branch" != "$upstream_default" ] || update_refuse 'preparation requires a task branch'
  [ "$(git -C "$root" remote get-url origin)" = "$fork_url" ] \
    && [ "$(git -C "$root" remote get-url canonical)" = "$upstream_url" ] || update_refuse 'configured source identities differ from expected'
  update_clean
  update_observed "$fork_url" "$fork_default" "$o"
  update_observed "$upstream_url" "$upstream_default" "$u"
  identity=$(printf '%s\n' 'schema=fm-upstream.v1' "root=$root" "branch=$branch" \
    "fork_url=$fork_url" "fork_default=$fork_default" "fork_head=$o" \
    "upstream_url=$upstream_url" "upstream_default=$upstream_default" "upstream_head=$u")
  if [ -e "$record" ] || [ -L "$record" ]; then
    retained=$(resolved_existing_dir "$record") || update_refuse 'missing task record'
    case "$retained/" in "$root/"*) update_refuse 'task record must be outside the isolated copy' ;; esac
    [ ! -L "$record" ] && [ -f "$retained/identity" ] && [ ! -L "$retained/identity" ] \
      && [ -f "$retained/conflicted-paths" ] && [ ! -L "$retained/conflicted-paths" ] \
      || update_refuse 'incomplete preparation record; preserve and inspect it'
    [ "$(< "$retained/identity")" = "$identity" ] || update_refuse 'attempt identity changed; retain existing evidence'
    if ! { git -C "$root" merge-base --is-ancestor "$o" HEAD \
      && git -C "$root" merge-base --is-ancestor "$u" HEAD; }; then
      update_refuse 'retained candidate lost fork or canonical ancestry'
    fi
  else
    [ "$(git -C "$root" rev-parse HEAD)" = "$o" ] || update_refuse 'new attempt must start at exact fork head'
    retained=$(resolved_existing_dir "$(dirname "$record")") || update_refuse 'missing task record parent'
    retained="$retained/$(basename "$record")"
    case "$retained/" in "$root/"*) update_refuse 'task record must be outside the isolated copy' ;; esac
    mkdir -m 700 "$retained" || update_refuse 'cannot create task record'
    (umask 077; printf '%s\n' "$identity" > "$retained/identity")
    update_fetch "$fork_url" "$o"
    update_fetch "$upstream_url" "$u"
    git -C "$root" merge-base "$o" "$u" >/dev/null || update_refuse 'unrelated or unknown histories'
    if git -C "$root" merge-base --is-ancestor "$u" "$o"; then
      classification=contained
    else
      classification=merge-pending
      if ! git -C "$root" -c rerere.enabled=false merge --no-ff --no-commit "$u"; then
        paths=$(git -C "$root" diff --name-only --diff-filter=U) || update_refuse 'cannot read conflicted paths'
        [ -n "$paths" ] || update_refuse 'integration failed; preserve the index and task record'
        (umask 077; printf '%s\n' "$paths" > "$retained/conflicted-paths")
        update_refuse 'merge conflicts; preserve the index and resolve the recorded paths'
      fi
    fi
    (umask 077; : > "$retained/conflicted-paths")
    printf 'preparation: %s %s..%s\n' "$classification" "$o" "$u"
  fi
  printf 'fork-head: %s\nupstream-head: %s\n' "$o" "$u"
  if [ "$classification" != merge-pending ]; then
    printf 'candidate: %s\ntree: %s\n' "$(git -C "$root" rev-parse HEAD)" "$(git -C "$root" rev-parse 'HEAD^{tree}')"
  fi
}

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  usage
  exit 0
fi
expected_origin=
case "${1:-}" in
  --prepare-upstream) shift; prepare_upstream "$@"; exit ;;
  --consume-origin)
    if [ "$#" -ne 2 ] || ! update_sha "$2"; then usage; exit 2; fi
    expected_origin=$2 ;;
  '') [ "$#" -eq 0 ] || { usage; exit 2; } ;;
  *) usage; exit 2 ;;
esac

"$SCRIPT_DIR/fm-guard.sh" || true

# --- self-update source ----------------------------------------------------

SELF_UPDATE_SOURCE_FILE="$FM_HOME/config/self-update-source"
SELF_UPDATE_REMOTE=""
SELF_UPDATE_BRANCH=""

self_update_source_refuse() {  # <reason>
  echo "error: $SELF_UPDATE_SOURCE_FILE: $1; fix it or remove it to update from origin" >&2
  exit 1
}

# Parse config/self-update-source into SELF_UPDATE_REMOTE and SELF_UPDATE_BRANCH.
# Absent leaves both empty (the origin path); anything present but unusable exits.
read_self_update_source() {
  local content remote branch extra lines
  [ -e "$SELF_UPDATE_SOURCE_FILE" ] || [ -L "$SELF_UPDATE_SOURCE_FILE" ] || return 0
  if [ -L "$SELF_UPDATE_SOURCE_FILE" ] || [ ! -f "$SELF_UPDATE_SOURCE_FILE" ] \
    || [ ! -r "$SELF_UPDATE_SOURCE_FILE" ]; then
    self_update_source_refuse "not a readable regular file"
  fi
  content=$(cat "$SELF_UPDATE_SOURCE_FILE") || self_update_source_refuse "cannot be read"
  lines=$(printf '%s\n' "$content" | grep -c '')
  [ "$lines" -eq 1 ] || self_update_source_refuse "expected exactly one line \"<remote> <branch>\""
  case "$content" in
    *[[:cntrl:]]*) self_update_source_refuse "contains a control character" ;;
  esac
  read -r remote branch extra <<EOF
$content
EOF
  if [ -z "$remote" ] || [ -z "$branch" ] || [ -n "$extra" ]; then
    self_update_source_refuse "expected exactly one line \"<remote> <branch>\""
  fi
  case "$remote" in
    -*|*/*) self_update_source_refuse "invalid remote name '$remote'" ;;
  esac
  git -C "$FM_ROOT" remote get-url "$remote" >/dev/null 2>&1 \
    || self_update_source_refuse "remote '$remote' does not exist in $FM_ROOT"
  case "$branch" in
    -*) self_update_source_refuse "invalid branch name '$branch'" ;;
  esac
  git check-ref-format "refs/heads/$branch" >/dev/null 2>&1 \
    || self_update_source_refuse "invalid branch name '$branch'"
  SELF_UPDATE_REMOTE=$remote
  SELF_UPDATE_BRANCH=$branch
}

[ -n "$expected_origin" ] || read_self_update_source

# --- main firstmate repo ---------------------------------------------------

classify_primary_activation() { # <before> <pin> <status>
  local handover="$FM_HOME/state/update-handover" completion='' diff_status
  # Default to unproved, including same-SHA retries after an interrupted reread.
  reread_firstmate=yes
  primary_restart=activation-unproved
  if [ "$3" = updated ] && [ -n "$1" ] && [ "$1" != "$2" ]; then
    diff_status=0
    git -C "$FM_ROOT" diff --quiet --no-ext-diff --no-textconv "$1" "$2" -- AGENTS.md CLAUDE.md || diff_status=$?
    if [ "$diff_status" -le 1 ]; then
      # Union of tracked launch registrations and modules across primary
      # harnesses (docs/turnend-guard.md, docs/calm.md). Ordinary bin/ helpers
      # and Pi's session-start supervisor child run from disk on demand.
      local launch_status=0
      git -C "$FM_ROOT" diff --quiet --no-ext-diff --no-textconv "$1" "$2" -- \
        .claude/settings.json .claude/skills .agents/skills/firstmate-calm \
        .claude/mods/firstmate-calm/.claude-plugin .claude/mods/firstmate-calm/hooks .claude/mods/firstmate-calm/lib \
        .codex/hooks.json .cursor/hooks.json .grok/hooks .agents/hooks.json .opencode/plugins \
        bin/fm-session-start.sh bin/fm-supervision-instructions.sh bin/fm-supervision-engine-lib.sh \
        bin/fm-harness.sh bin/fm-codex-stop-park.sh bin/fm-wake-lib.sh \
        docs/supervision-protocols/{agy,claude,codex,codex-checkpoint,cursor,grok,omp,opencode,pi,supervision-host,unknown}.md \
        .pi/extensions .omp/extensions ':(exclude).pi/extensions/lib/fm-sessionstart-supervisor.mjs' || launch_status=$?
      if [ "$launch_status" -le 1 ]; then
        if [ "$diff_status" -eq 0 ]; then reread_firstmate=no; fi
        if [ "$launch_status" -eq 0 ]; then primary_restart=no; else primary_restart=launch-resources-changed; fi
      fi
    fi
  fi
  if [ -e "$handover" ] || [ -L "$handover" ]; then
    if ! { [ -f "$handover" ] && [ ! -L "$handover" ] \
      && IFS= read -r completion < "$handover" && [ "$completion" = 'primary-restart: complete' ]; }; then
      primary_restart=pending
    fi
  fi
}

reread_firstmate=no
primary_before=
if [ -n "$expected_origin" ]; then
  primary_before=$(git -C "$FM_ROOT" rev-parse --verify HEAD 2>/dev/null) || primary_before=
fi
if [ -n "$SELF_UPDATE_REMOTE" ]; then
  echo "self-update source: $SELF_UPDATE_REMOTE $SELF_UPDATE_BRANCH (config/self-update-source)"
  primary_base="refs/remotes/$SELF_UPDATE_REMOTE/$SELF_UPDATE_BRANCH"
  if git -C "$FM_ROOT" fetch --quiet --no-tags "$SELF_UPDATE_REMOTE" \
    "+refs/heads/$SELF_UPDATE_BRANCH:$primary_base" 2>/dev/null; then
    ff_target "$FM_ROOT" "firstmate" "$primary_base" no no
  else
    FF_STATUS="skipped"
    FF_INSTR=""
    echo "firstmate: skipped: fetch of $SELF_UPDATE_REMOTE $SELF_UPDATE_BRANCH failed"
  fi
else
  ff_target "$FM_ROOT" "firstmate" origin no no '' '' "$expected_origin"
fi
if [ -n "$expected_origin" ]; then
  if [ "$FF_STATUS" = skipped ]; then
    echo 'reread-firstmate: no'
    echo 'restart-secondmates: none'
    echo 'nudge-secondmates: none'
    exit 1
  fi
  classify_primary_activation "$primary_before" "$expected_origin" "$FF_STATUS"
elif [ "$FF_STATUS" = updated ] && [ -n "$FF_INSTR" ]; then
  reread_firstmate=yes
fi
if [ "$FF_STATUS" = "updated" ]; then
  # A fast-forward changes bin/'s bytes out from under any locally armed
  # fm-procevent-when watch's trust binding, with no tampering involved; left
  # alone, the very next fire is refused and the watch dies silently. Refresh
  # every such watch now, right after the update that broke it. FM_ROOT_OVERRIDE
  # is passed explicitly rather than relying on the script's own location: this
  # process's own FM_ROOT is the repo that was just updated, which is not
  # always where this very script file happens to live (FM_ROOT_OVERRIDE, as
  # this test suite uses to point fm-update.sh at a fixture checkout).
  FM_HOME="$FM_HOME" FM_ROOT_OVERRIDE="$FM_ROOT" "$SCRIPT_DIR/fm-procevent-when.sh" rebind-all || true
fi

# --- secondmates -----------------------------------------------------------
# Every live secondmate this pass leaves on the update target is restarted,
# whether it advanced or was already there. The header above owns why the git
# diff does not gate that, and which two conditions - a skipped home, an
# unprovable runtime - are the only ways a live mate stays out of the restart set.

# FF_NUDGE_WINDOWS and FF_SEEN_HOMES are the sweep's own accumulators and are
# reset here per its contract; the instruction-gated nudge set is the session-start
# sweep's threshold, not this command's, so only the two sets below are read.
FF_NUDGE_WINDOWS=""
FF_SEEN_HOMES=""
FF_RESTART_WINDOWS=""
FF_STEER_WINDOWS=""

secondmate_agent_may_be_alive() {  # <id>
  local id=$1 meta="$STATE/$1.meta" remote_host state=unreadable
  remote_host=$(fm_meta_get "$meta" remote_host)
  if [ -n "$remote_host" ]; then
    state=$("$SCRIPT_DIR/fm-on.sh" "$id" \
      fm-remote-secondmate-control.sh state "$id" < /dev/null 2>/dev/null) || state=unreadable
    case "$state" in alive) ;; dead|missing) return 1 ;; *) return 2 ;; esac
  elif fm_backend_validate_task_endpoint "$meta" "$id" >/dev/null 2>&1; then
    state=$(fm_backend_agent_state "$FM_BACKEND_VALIDATED_BACKEND" \
      "$FM_BACKEND_VALIDATED_TARGET" 2>/dev/null) || state=unreadable
  fi
  case "$state" in
    dead|missing) return 1 ;;
    *) return 0 ;;
  esac
}

selector_claimed() {  # <selector>
  case " $FF_RESTART_WINDOWS $FF_STEER_WINDOWS " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

# Route one secondmate whose home this pass left on the target commit. Restart is
# the outcome unless its runtime cannot prove one, in which case it keeps the
# re-read steer and is reported as a nudge rather than as a reload. A stopped
# endpoint has no agent to replace and is left to startup recovery.
claim_settled_secondmate() {  # <id>
  local id=$1
  selector_claimed "fm-$id" && return 0
  secondmate_agent_may_be_alive "$id" || return 0
  if fm_secondmate_restart_capable "$STATE/$id.meta"; then
    FF_RESTART_WINDOWS="$FF_RESTART_WINDOWS fm-$id"
  else
    FF_STEER_WINDOWS="$FF_STEER_WINDOWS fm-$id"
  fi
}

# bin/fm-ff-lib.sh calls this for each local home it left AT the base with a live
# endpoint - status "updated" or "current" alike. A skipped home never gets here.
fm_ff_after_secondmate_settled() {  # <id> <home> <window> <status> <instr>
  # Same bin/-changed-out-from-under-a-watch problem as the primary home
  # above, for a local secondmate's own worktree; "current" means bin/ did
  # not move there this pass, so there is nothing to rebind. Run the
  # secondmate's OWN copy of the script, explicitly overriding FM_ROOT to its
  # own worktree rather than letting an outer FM_ROOT_OVERRIDE (this process's
  # own, if the caller set one) leak into the child and misscope it.
  if [ "${4:-}" = "updated" ] && [ -x "$2/bin/fm-procevent-when.sh" ]; then
    FM_HOME="$2" FM_ROOT_OVERRIDE="$2" "$2/bin/fm-procevent-when.sh" rebind-all || true
  fi
  claim_settled_secondmate "$1"
}

# The local secondmate target: origin by default, or the primary's resulting
# default-branch commit under a configured self-update source (see header).
secondmate_base=origin
if [ -n "$SELF_UPDATE_REMOTE" ]; then
  if secondmate_base=$(primary_head_commit "$FM_ROOT"); then
    FF_IMPORT_FROM="$FM_ROOT"
  else
    secondmate_base=""
  fi
fi

# Live direct reports first: state/<id>.meta with kind=secondmate carries the
# authoritative home= path.
if [ -n "$secondmate_base" ]; then
  sweep_live_secondmate_metas "$STATE" "$secondmate_base" yes
else
  echo "local secondmates: skipped: primary default-branch commit cannot be resolved"
fi

# Registry backstop: a secondmate registered in data/secondmates.md but without
# a live meta (e.g. between restarts) is still its persistent on-disk home.
if [ -f "$SECONDMATES_MD" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "- "*) ;;
      *) continue ;;
    esac
    if ! secondmate_registry_parse_line "$line"; then
      echo "secondmate registry: skipped malformed entry: $line" >&2
      continue
    fi
    id=$SECONDMATE_REGISTRY_ID
    home=$SECONDMATE_REGISTRY_HOME
    if [ "$SECONDMATE_REGISTRY_REMOTE" -eq 1 ]; then
      if remote_out=$(FM_REMOTE_EXPECTED_ROUTE_LINE="$line" "$SCRIPT_DIR/fm-on.sh" "$id" fm-remote-secondmate-control.sh update "$id" < /dev/null 2>&1); then
        if ! secondmate_registry_line_for_id "$SECONDMATES_MD" "$id" || [ "$SECONDMATE_REGISTRY_LINE" != "$line" ]; then
          echo "remote secondmate $id: route changed during update; preserving records and refusing restart" >&2
          continue
        fi
        remote_result=$(printf '%s\n' "$remote_out" | tail -1)
        case "$remote_result" in
          synced:*)
            remote_detail=${remote_result#synced: }
            # The host reports its advance as "<commit> instr=<paths>"; a host
            # whose Firstmate copy predates that suffix reports the commit alone.
            # The suffix is now reporting detail only: the routing below no longer
            # reads it, so an older host's silence can no longer downgrade a
            # restartable mate to a steer.
            case "$remote_detail" in
              *' instr='*)
                remote_instr=${remote_detail##* instr=}
                remote_commit=${remote_detail%% instr=*}
                ;;
              *) remote_instr=""; remote_commit=$remote_detail ;;
            esac
            if [ -n "$remote_instr" ]; then
              echo "remote secondmate $id: updated on $SECONDMATE_REGISTRY_HOST ($remote_commit, instructions changed: $remote_instr)"
            else
              echo "remote secondmate $id: updated on $SECONDMATE_REGISTRY_HOST ($remote_commit)"
            fi
            if [ -f "$STATE/$id.meta" ] && grep -qx 'kind=secondmate' "$STATE/$id.meta"; then
              claim_settled_secondmate "$id"
            fi
            ;;
          current:*)
            echo "remote secondmate $id: already current on $SECONDMATE_REGISTRY_HOST (${remote_result#current: })"
            # Already on the target commit is a SUCCESSFUL update of that home,
            # so it earns the same restart as one that had to advance.
            if [ -f "$STATE/$id.meta" ] && grep -qx 'kind=secondmate' "$STATE/$id.meta"; then
              claim_settled_secondmate "$id"
            fi
            ;;
          *) echo "remote secondmate $id: skipped on $SECONDMATE_REGISTRY_HOST: malformed update result" >&2 ;;
        esac
      else
        echo "remote secondmate $id: skipped on $SECONDMATE_REGISTRY_HOST: ${remote_out%%$'\n'*}" >&2
      fi
    elif [ -n "$secondmate_base" ]; then
      process_secondmate "$id" "$home" "" "$secondmate_base" yes
    fi
  done < <(cat "$SECONDMATES_MD")
fi

# --- caller action summary -------------------------------------------------

# claim_settled_secondmate puts each live settled mate in exactly one set, so the
# two lines below are disjoint by construction: no mate is ever restarted and
# then also steered about the instructions it just relaunched on.

if [ -n "$expected_origin" ]; then echo "primary-restart: $primary_restart"; fi
echo "reread-firstmate: $reread_firstmate"
echo "restart-secondmates:${FF_RESTART_WINDOWS:- none}"
echo "nudge-secondmates:${FF_STEER_WINDOWS:- none}"
