#!/usr/bin/env bash
# Relaunch a REMOTE secondmate onto a new harness, model, or effort, then
# republish this parent's own route record to match what the host confirmed.
#
# Usage: fm-remote-secondmate-relaunch.sh <id> <harness> <model|default|-> <effort|default|->
#
# bin/fm-remote-secondmate-control.sh's relaunch verb runs entirely on the
# secondmate's own host and can only rewrite that host's own endpoint record;
# this parent's route record (state/<id>.meta here, marked remote_host=... to
# a different machine) is a separate file that verb has no access to. Running
# the relaunch alone therefore leaves this file naming the runtime the mate
# used to run, not the one it runs now.
#
# This wrapper first converges inherited material for this mate.
# It then runs the host-local relaunch through
# bin/fm-on.sh exactly as secondmate-provisioning documents, and reads
# the confirmed harness, model, and effort back out of the endpoint's own
# route report - the same read-back-from-the-endpoint shape bin/fm-spawn.sh
# already uses when it first records a remote route - and republishes this
# home's own metadata to match. A failed or refused relaunch leaves this
# parent's record untouched.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"

die() { printf 'error: %s\n' "$1" >&2; exit 1; }
refuse_relaunch() { printf 'error: %s\n' "$1" >&2; exit 4; }
usage() { sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

[ "$#" -eq 4 ] || usage
ID=$1
HARNESS=$2
MODEL=$3
EFFORT=$4
case "$ID" in ''|-*|*[!A-Za-z0-9._-]*) die "invalid secondmate id: $ID" ;; esac

META="$STATE/$ID.meta"
[ -f "$META" ] && [ ! -L "$META" ] || die "no metadata for $ID at $META"
[ -n "$(fm_meta_get "$META" remote_host)" ] \
  || die "task $ID is not a remotely placed secondmate; use bin/fm-control.sh $ID relaunch instead"

REG="${FM_DATA_OVERRIDE:-$FM_HOME/data}/secondmates.md"
secondmate_registry_line_for_id "$REG" "$ID" && [ "$SECONDMATE_REGISTRY_REMOTE" -eq 1 ] \
  || die "remote route is unavailable"
ROUTE_LINE=$SECONDMATE_REGISTRY_LINE
SESSION=$SECONDMATE_REGISTRY_SESSION
BINDING=$(secondmate_registry_parent_binding "$META") || die "parent binding is invalid"
# shellcheck source=bin/fm-config-inherit-lib.sh
. "$SCRIPT_DIR/fm-config-inherit-lib.sh"
# shellcheck source=bin/fm-launch-config-lib.sh
. "$SCRIPT_DIR/fm-launch-config-lib.sh"
for setting in $FM_INHERITABLE_CONFIG; do
  case "$setting" in
    launch-env-allowlist|claude-permission-mode|codex-approval-mode|lavish-axi-host)
      if ! VALIDATION=$(fm_read_launch_setting "${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/$setting" 2>&1 >/dev/null); then
        refuse_relaunch "invalid inherited config/$setting; relaunch not attempted${VALIDATION:+: ${VALIDATION#error: }}"
      fi
      ;;
  esac
done
if ! PUSH_OUT=$(FM_CONFIG_PUSH_RELAUNCH_ID="$ID" \
  FM_REMOTE_EXPECTED_PARENT_BINDING="$BINDING" FM_REMOTE_EXPECTED_ROUTE_LINE="$ROUTE_LINE" \
  "$SCRIPT_DIR/fm-config-push.sh" </dev/null 2>&1); then
  refuse_relaunch "inherited config push failed for $ID; relaunch not attempted"$'\n'"$PUSH_OUT"
fi
RELAUNCH_OUT=$(FM_REMOTE_EXPECTED_PARENT_BINDING="$BINDING" FM_REMOTE_EXPECTED_ROUTE_LINE="$ROUTE_LINE" "$SCRIPT_DIR/fm-on.sh" "$ID" fm-remote-secondmate-control.sh \
  relaunch "$ID" "$HARNESS" "$MODEL" "$EFFORT" </dev/null 2>&1) || {
  rc=$?
  printf '%s\n' "$RELAUNCH_OUT" >&2
  [ "$rc" -ne 4 ] || rc=1
  exit "$rc"
}
printf '%s\n' "$RELAUNCH_OUT"

# The confirmed identity comes from the route block the host prints after a
# successful relaunch, never from the human-readable "relaunched ..." summary
# line: a relaunch onto "default" prints that literal word there, while the
# endpoint's own record - and this parent's, to match it - store an empty
# field for "no explicit pin".
[ "$(secondmate_registry_output_field "$RELAUNCH_OUT" schema)" \
  = fm-remote-secondmate-control.v1 ] \
  || die "the host relaunched $ID but reported no route confirmation to record"
NEW_HARNESS=$(secondmate_registry_output_field "$RELAUNCH_OUT" harness)
NEW_MODEL=$(secondmate_registry_output_field "$RELAUNCH_OUT" model)
NEW_EFFORT=$(secondmate_registry_output_field "$RELAUNCH_OUT" effort)
[ -n "$NEW_HARNESS" ] || die "the host's route confirmation carried no harness to record"

META_LOCK=$(fm_meta_lock_path "$META") || die "metadata lock path is invalid for $ID"
fm_lock_acquire_wait "$META_LOCK"
if ! secondmate_registry_line_for_id "$REG" "$ID" || [ "$SECONDMATE_REGISTRY_LINE" != "$ROUTE_LINE" ] || [ "$(secondmate_registry_parent_binding "$META")" != "$BINDING" ]; then
  fm_lock_release "$META_LOCK"
  die "route changed during relaunch; preserving endpoint records"
fi
NEW_BACKEND=$(secondmate_registry_output_field "$RELAUNCH_OUT" backend)
NEW_TARGET=$(secondmate_registry_output_field "$RELAUNCH_OUT" target)
RECORDED_BACKEND=$(secondmate_registry_meta_field "$META" remote_backend || true)
BACKEND_MATCH=0
if [ -n "$NEW_BACKEND" ] && [ "$NEW_BACKEND" = "$RECORDED_BACKEND" ]; then
  BACKEND_MATCH=1
elif [ "$NEW_BACKEND" = herdr ] && [ -z "$RECORDED_BACKEND" ] &&
  secondmate_registry_parent_matches "$META" "$ID" "$SECONDMATE_REGISTRY_HOST" "$SECONDMATE_REGISTRY_ROOT" "$SECONDMATE_REGISTRY_HOME" "$SESSION"; then
  # Readability of a pre-Rex parent is established by the same exact proof;
  # no backend field is filled or defaulted during this publication.
  BACKEND_MATCH=1
fi
if [ -z "$NEW_TARGET" ] || [ "$BACKEND_MATCH" != 1 ] || { [ "$NEW_BACKEND" = herdr ] && { [ "$(secondmate_registry_output_field "$RELAUNCH_OUT" herdr_session)" != "$SESSION" ] || [ "${NEW_TARGET%%:*}" != "$SESSION" ]; }; }; then
  fm_lock_release "$META_LOCK"
  die "relaunch returned a contradictory endpoint identity; preserving records"
fi
META_TMP=$(mktemp "$STATE/.fm-remote-relaunch-meta.XXXXXX") || {
  fm_lock_release "$META_LOCK"
  die "cannot stage the updated record"
}
{
  printf 'harness=%s\n' "$NEW_HARNESS"
  printf 'model=%s\n' "$NEW_MODEL"
  printf 'effort=%s\n' "$NEW_EFFORT"
  printf 'remote_target=%s\n' "$NEW_TARGET"
} >> "$META_TMP"
# Every other line is preserved in its original relative order after the
# refreshed harness/model/effort. A pr= line's own identity region (pr_head=
# and the control_relaunch_tx/x_* lifecycle and relay fields
# fm_pr_metadata_identity_parse allows after it) must stay LAST in the record:
# that parser rejects any other key following pr=, so writing
# harness/model/effort after it would break PR movement monitoring on a task
# that already had one armed.
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    harness=*|model=*|effort=*|remote_target=*) ;;
    *) printf '%s\n' "$line" >> "$META_TMP" ;;
  esac
done < "$META"
chmod 0600 "$META_TMP"
mv -f -- "$META_TMP" "$META"
fm_lock_release "$META_LOCK"
