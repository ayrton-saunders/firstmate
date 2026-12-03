#!/usr/bin/env bash
# Offline health answers, incident debounce, singleton cadence and durable check delivery.
set -u
# shellcheck source=tests/watch-triage-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/watch-triage-helpers.sh"

TMP_ROOT=$(fm_test_tmproot fm-discord-health)
case_dir="$TMP_ROOT/discord-health"
make_case discord-health
fakebin="$case_dir/fakebin"
state="$case_dir/state"
config="$case_dir/config-override"
home="$case_dir/home"
mkdir -p "$config" "$home/config"
home=$(realpath "$home")
python=$(command -v python3) || fail 'python3 unavailable'
helper="$ROOT/bin/fm-discord-health.py"
manifest="$case_dir/fixture manifest"

for role in parent transport; do
  {
    printf '#!%s\n' "$python"
    printf 'ROLE = "%s"\n' "$role"
    cat <<'PY'
import json, os, pathlib, subprocess, sys, time
base = pathlib.Path(__file__).parent.parent
expected = [str(base / 'fixture manifest'), '--role', 'parent'] if ROLE == 'parent' else []
with (base / 'reads').open('a') as log:
    print(ROLE, file=log)
assert sys.argv[1:] == expected
assert 'FM_TEST_DISCORD_HEALTH_SECRET' not in os.environ
mode = (base / (ROLE + '.mode')).read_text().strip()
answer = {'role': ROLE, 'ok': True, 'check': None, 'diagnostic': 'FAKE_SECRET'}
print('FAKE_SECRET stderr', file=sys.stderr)
rc = 0
if mode in ('refuse', 'refuse-255'):
    answer.update(ok=False, check='FAKE_SECRET reason')
    rc = 1 if mode == 'refuse' else 255
elif mode == 'wrong':
    answer['role'] = 'parent' if ROLE == 'transport' else 'transport'
elif mode == 'contradict':
    rc = 1
elif mode == 'route':
    sys.exit(255)
elif mode == 'multiple':
    print('{}')
elif mode == 'large-255':
    rc = 255
elif mode == 'hang':
    child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])
    (base / (ROLE + '.pids')).write_text(f'{os.getpid()} {child.pid}\n')
    time.sleep(60)
print(json.dumps(answer))
if mode in ('large', 'large-255'):
    print(' ' * 20000)
sys.exit(rc)
PY
  } > "$fakebin/$role"
  chmod +x "$fakebin/$role"
done
export FM_TEST_DISCORD_HEALTH_SECRET=FAKE_SECRET
binding="$config/discord-health.json"
jq -n --arg home "$home" --arg parent "$fakebin/parent" --arg manifest "$manifest" --arg transport "$fakebin/transport" \
  '{enabled:true,domain:"legacy",home:$home,parent_health:$parent,parent_manifest:$manifest,transport_adapter:$transport}' > "$case_dir/enabled"
mode() { printf '%s\n' "$2" > "$case_dir/$1.mode"; }
sample() { "$python" -I "$helper" tick "$1" "$config" "$state" "$2"; }
receipt() { "$python" -I "$helper" published "$state" "$1" || fail 'could not record publication'; }
edge() { printf '%s\n' "$1" | awk -F '\t' -v prefix="discord-health:$2:" 'index($1,prefix)==1 { print $1 }'; }
check_has() { [[ "$1" == *"$2"* ]] || fail "missing expected text: $2"; }
check_no_edge() { [[ "$1" != *discord-health:* ]] || fail 'unexpected incident edge'; }

helper_cases() {
  local result previous current role sibling outage recovery reads attempted_outage
  [ -z "$(sample "$home" 1000)" ] || fail 'absent binding not silent'
  printf '{"enabled":false}\n' > "$binding"
  [ -z "$(sample "$home" 1000)" ] || fail 'disabled binding not silent'
  printf '{"enabled":true,"secret":"FAKE_SECRET"}\n' > "$binding"
  result=$(sample "$home" 1000)
  check_has "$result" 'configuration is invalid'
  [[ "$result" != *FAKE_SECRET* ]] || fail 'config material leaked'
  receipt "$(edge "$result" config)"
  [ -z "$(sample "$home" 1060)" ] || fail 'invalid binding warned twice'
  cp "$case_dir/enabled" "$binding"
  [ -z "$(sample "$case_dir" 1120)" ] || fail 'copied binding was accepted'
  [ ! -e "$case_dir/reads" ] || fail 'off or invalid binding ran a probe'

  mode parent ok; mode transport ok
  result=$(sample "$home" 1200)
  check_has "$result" $'due\t1260'
  check_no_edge "$result"
  [ "$(sample "$home" 1259)" = "$result" ] || fail 'early tick changed deadline'
  [ "$(wc -l < "$case_dir/reads" | tr -d ' ')" = 2 ] || fail 'early tick re-read health'
  mode parent wrong; mode transport route
  check_no_edge "$(sample "$home" 1260)"
  mode parent ok; mode transport contradict
  result=$(sample "$home" 1320)
  check_has "$result" 'could not read transport health (invalid health answer)'
  [ -z "$(edge "$result" parent)" ] || fail 'intermittent parent failure alerted'
  previous=$(edge "$result" transport)
  receipt "$previous"
  mode parent large; mode transport ok
  check_no_edge "$(sample "$home" 1380)"
  mode parent refuse; mode transport multiple
  result=$(sample "$home" 1440)
  check_has "$result" 'parent health check refused'
  [[ "$result" != *FAKE_SECRET* ]] || fail 'raw refusal leaked'
  receipt "$(edge "$result" parent)"
  mode parent ok; mode transport ok
  check_no_edge "$(sample "$home" 1500)"
  mode parent route
  result=$(sample "$home" 1560)
  check_has "$result" 'transport health recovered'
  [ "$(edge "$result" transport)" = "${previous%:outage}:recovery" ] || fail 'episode not retained'
  receipt "$(edge "$result" transport)"
  mode parent ok; mode transport route
  check_no_edge "$(sample "$home" 1620)"
  mode transport hang
  result=$(sample "$home" 1680)
  check_has "$result" 'parent health recovered'
  check_has "$result" 'could not read transport health (read timed out)'
  current=$(edge "$result" transport)
  [ "$current" != "$previous" ] || fail 'separate incidents reused a key'
  descendants_gone transport
  rm -f "$binding"
  sample "$home" 1740 >/dev/null
  cp "$case_dir/enabled" "$binding"
  mode transport ok
  check_no_edge "$(sample "$home" 1740)"
  for role in parent transport; do
    rm -f "$binding"
    sample "$home" 1800 >/dev/null
    cp "$case_dir/enabled" "$binding"
    mode parent ok; mode transport ok
    mode "$role" wrong
    sibling=parent
    [ "$role" != parent ] || sibling=transport
    check_no_edge "$(sample "$home" 1800)"
    result=$(sample "$home" 1860)
    check_has "$result" "could not read $role health (invalid health answer)"
    [ -z "$(edge "$result" "$sibling")" ] || fail 'wrong-role envelope affected the other role'
  done

  rm -f "$binding"
  sample "$home" 1920 >/dev/null
  cp "$case_dir/enabled" "$binding"
  mode parent refuse; mode transport refuse
  check_no_edge "$(sample "$home" 1920)"
  result=$(sample "$home" 1980) || fail 'outage sample failed'
  check_has "$result" 'parent health check refused'
  check_has "$result" 'transport health check refused'
  outage=$(edge "$result" parent)
  attempted_outage=$(edge "$result" transport)
  if "$python" -I "$helper" attempting "$state" "$outage" "$attempted_outage" >/dev/null 2>&1; then
    fail 'attempting accepted more than one key'
  fi
  "$python" -I "$helper" attempting "$state" "$attempted_outage" || fail 'could not mark attempted outage'
  mkdir "$state/.wake-queue" || fail 'could not simulate unreadable wake queue'
  mode parent ok; mode transport ok
  [ "$(edge "$(sample "$home" 2040)" parent)" = "$outage" ] || fail 'first good read cleared pending outage'
  result=$(sample "$home" 2100) || fail 'unreadable queue blocked recovery sample'
  rmdir "$state/.wake-queue" || fail 'could not restore wake queue'
  [ -z "$(edge "$result" parent)" ] || fail 'unattempted outage produced a notice after recovery'
  check_has "$result" 'transport health recovered'
  recovery=$(edge "$result" transport)
  [ "$recovery" = "${attempted_outage%:outage}:recovery" ] || fail 'attempted outage without a queue row lost its recovery'
  receipt "$attempted_outage"
  mode parent refuse; mode transport refuse
  [ "$(edge "$(sample "$home" 2160)" transport)" = "$recovery" ] || fail 'first failure or stale receipt cleared pending recovery'
  result=$(sample "$home" 2220) || fail 'renewed outage sample failed'
  check_has "$result" 'parent health check refused'
  current=$(edge "$result" parent)
  [ "$current" != "$outage" ] || fail 'canceled outage reused its episode key'
  [ -z "$(edge "$result" transport)" ] || fail 'unqueued recovery produced a second outage notice'
  receipt "$outage"
  [ "$(edge "$(sample "$home" 2220)" parent)" = "$current" ] || fail 'stale outage receipt cleared the new outage'
  receipt "$current"
  mode transport ok
  check_no_edge "$(sample "$home" 2280)"
  result=$(sample "$home" 2340) || fail 'later recovery sample failed'
  [ "$(edge "$result" transport)" = "$recovery" ] || fail 'canceled recovery did not keep the original episode open'

  rm -f "$binding"
  sample "$home" 1000 >/dev/null
  cp "$case_dir/enabled" "$binding"
  result=$(sample "$home" 1000)
  check_has "$result" $'due\t1060'
  check_no_edge "$result"
  reads=$(line_count "$case_dir/reads")
  result=$(sample "$home" 999)
  check_has "$result" $'due\t1059'
  check_no_edge "$result"
  [ "$(sample "$home" 1000)" = "$result" ] || fail 'clamped deadline did not survive rearm'
  [ "$(line_count "$case_dir/reads")" = "$reads" ] || fail 'backward clock step replayed a probe'
  check_has "$(sample "$home" 1059)" 'parent health check refused'

  for role in parent transport; do
    rm -f "$binding"
    sample "$home" 2300 >/dev/null
    cp "$case_dir/enabled" "$binding"
    mode parent ok; mode transport ok
    mode "$role" refuse
    check_no_edge "$(sample "$home" 2300)"
    mode "$role" ok
    "$python" -I - "$role" "$helper" tick "$home" "$config" "$state" 2360 <<'PY' || fail 'stop at verdict boundary failed'
import json, os, runpy, signal, sys

role = sys.argv.pop(1)
loads = json.loads

def stop_after_verdict(*args, **kwargs):
    answer = loads(*args, **kwargs)
    if isinstance(answer, dict) and answer.get('role') == role:
        os.kill(os.getpid(), signal.SIGTERM)
    return answer

json.loads = stop_after_verdict
sys.argv.pop(0)
runpy.run_path(sys.argv[0], run_name='__main__')
PY
    mode "$role" refuse
    check_no_edge "$(sample "$home" 2420)"
    check_has "$(sample "$home" 2480)" "$role health check refused"
  done
  rm -f "$binding"
  sample "$home" 2540 >/dev/null
  cp "$case_dir/enabled" "$binding"
  mode parent refuse-255; mode transport refuse-255
  check_no_edge "$(sample "$home" 2540)"
  result=$(sample "$home" 2600)
  check_has "$result" 'parent health check refused'
  check_has "$result" 'could not read transport health (route or executable unavailable)'
  [[ "$result" != *'transport health check refused'* && "$result" != *FAKE_SECRET* ]] || fail 'transport route failure surfaced an unconfirmed refusal or raw output'

  rm -f "$binding"
  sample "$home" 2660 >/dev/null
  cp "$case_dir/enabled" "$binding"
  mode parent large-255; mode transport large-255
  check_no_edge "$(sample "$home" 2660)"
  result=$(sample "$home" 2720)
  check_has "$result" 'could not read parent health (invalid health answer)'
  check_has "$result" 'could not read transport health (route or executable unavailable)'
  [[ "$result" != *FAKE_SECRET* ]] || fail 'oversized output leaked'
  rm -f "$binding"
  sample "$home" 2780 >/dev/null || fail 'could not reset oversized probe baseline'
  cp "$case_dir/enabled" "$binding"
  mode parent ok; mode transport large
  result=$(sample "$home" 2780) || fail 'first oversized healthy sample failed'
  check_has "$result" $'due\t2840'
  check_no_edge "$result"
  result=$(sample "$home" 2840) || fail 'second oversized healthy sample failed'
  check_has "$result" 'could not read transport health (invalid health answer)'
  [ "$(grep -c '^discord-health:' <<< "$result")" -eq 1 ] || fail 'expected only the transport outage'
  [[ "$(edge "$result" transport)" == *:outage ]] || fail 'oversized healthy answer did not open an outage'
  [[ "$result" != *FAKE_SECRET* ]] || fail 'oversized healthy output leaked'
  pass 'strict private health envelopes, bounded reads and independent episodes'
}

descendants_gone() {
  local pid n status
  [ -s "$case_dir/$1.pids" ] || { fail 'the hanging probe did not start its child'; return; }
  while read -r pid; do
    for ((n=0; n<100; n++)); do
      status=$(ps -o stat= -p "$pid" 2>/dev/null || true)
      [[ -z "$status" || "$status" == *Z* ]] && break
      sleep 0.1
    done
    [ "$n" -lt 100 ] || fail 'probe descendant still running'
  done < <(tr ' ' '\n' < "$case_dir/$1.pids")
}

watch_cases() {
  local pid epoch result reads lock offset parent_outage transport_outage
  epoch=$(date +%s)
  {
    printf '#!/bin/sh\nreal_python="%s"\n' "$python"
    cat <<'SH'
case "${2:-}:${3:-}" in
  */fm-discord-health.py:tick)
    printf 'tick\n' >> "${0%/*}/../helper-calls"
    IFS= read -r now < "${0%/*}/../clock"
    set -- "$1" "$2" "$3" "$4" "$5" "$6" "$now" ;;
  */fm-discord-health.py:published)
    if [ -e "${0%/*}/../stop-before-receipt" ]; then
      rm -f "${0%/*}/../stop-before-receipt"
      kill -TERM "$PPID"
      exit 1
    fi ;;
esac
exec "$real_python" "$@"
SH
  } > "$fakebin/python3"
  chmod +x "$fakebin/python3"
  printf '%s\n' "$epoch" > "$case_dir/clock"
  # An enabled copy under the home must not override the resolved config root.
  cp "$case_dir/enabled" "$home/config/discord-health.json"
  rm -f "$binding" "$case_dir/reads" "$state/.discord-health.json"
  start_watch; pid=$!
  wait_poll_cycle "$state" "$pid" || fail 'absent watcher did not complete a poll'
  reap "$pid"
  [ ! -e "$case_dir/helper-calls" ] || fail 'absent binding invoked helper'
  printf '{"enabled":false}\n' > "$binding"
  start_watch; pid=$!
  wait_poll_cycle "$state" "$pid" || fail 'disabled watcher did not complete a poll'
  reap "$pid"
  [ ! -e "$case_dir/reads" ] || fail 'disabled binding ran a probe'
  [ ! -s "$case_dir/wake" ] || fail 'disabled binding woke supervision'

  printf '{"enabled":true,"enabled":false}\n' > "$binding"
  start_watch; pid=$!
  wait_for_exit "$pid" 200 || fail 'duplicate enable flag was treated as disabled'
  [ ! -e "$case_dir/reads" ] || fail 'ambiguous binding ran a probe'
  drain_and_ack 'configuration is invalid'

  cp "$case_dir/enabled" "$binding"
  mode parent ok; mode transport ok
  start_watch; pid=$!
  wait_lines "$case_dir/reads" 2 || fail 'watcher did not sample both sides'
  wait_poll_cycle "$state" "$pid" || fail 'healthy watcher did not complete a poll'
  [ ! -s "$case_dir/wake" ] || fail 'healthy tick woke supervision'
  reap "$pid"
  start_watch; pid=$!
  wait_poll_cycle "$state" "$pid" || fail 'rearmed watcher did not complete a poll'
  [ "$(line_count "$case_dir/reads")" = 2 ] || fail 'rearm sampled early'
  reap "$pid"

  mode parent refuse; mode transport route
  # A real task signal makes the cycle exit early; the due health tick still runs.
  set_clock 60
  printf 'done: fixture early wake\n' > "$state/fixture.status"
  start_watch; pid=$!
  wait_for_exit "$pid" 100 || fail 'early task signal not surfaced'
  check_has "$(< "$case_dir/wake")" "signal: $state/fixture.status"
  [ "$(line_count "$case_dir/reads")" = 4 ] || fail 'early wake starved health tick'
  drain_and_ack 'fixture early wake'
  rm -f "$state/fixture.status"

  set_clock 120
  for lock in "$state/.wake-queue.lock" "$state/.watcher-down.lock"; do
    mkdir "$lock" || fail 'could not create fixture lock'
    printf '%s\n' "$$" > "$lock/pid"
    (
      # These overrides are intentionally local to the lock fixture.
      # shellcheck disable=SC2030
      export FM_HOME="$home" FM_STATE_OVERRIDE="$state" FM_CONFIG_OVERRIDE="$config" PATH="$fakebin:$PATH"
      # shellcheck source=/dev/null
      . "$WATCH"
      discord_health_tick
    ) > "$case_dir/wake" &
    pid=$!
    wait_for_exit "$pid" 150 || fail "Discord publication did not return with ${lock##*/} held"
    [ ! -s "$case_dir/wake" ] || fail 'lock failure surfaced a check'
    rm -f "$lock/pid"
    rmdir "$lock"
  done
  [ "$(line_count "$case_dir/reads")" = 6 ] || fail 'outage tick did not sample both probes once'
  result=$(sample "$home" "$((epoch + 120))")
  check_has "$result" 'parent health check refused'
  check_has "$result" 'could not read transport health'

  # Make append fail without intercepting the queue API, then restore it.
  rm -f "$state/.wake-queue.seq"
  mkdir "$state/.wake-queue.seq"
  start_watch; pid=$!
  wait_poll_cycle "$state" "$pid" || fail 'append failure exited the watcher'
  [ ! -s "$case_dir/wake" ] || fail 'failed append surfaced a check'
  reap "$pid"
  rmdir "$state/.wake-queue.seq"
  touch "$case_dir/stop-before-receipt"
  start_watch; pid=$!
  wait_for_exit "$pid" 200
  [ "$?" -ne 124 ] || fail 'interrupted publication did not stop'
  [ ! -s "$case_dir/wake" ] || fail 'crash fixture did not cut off presentation'
  start_watch; pid=$!
  wait_for_exit "$pid" 200 || fail 'outage not surfaced after restart'
  [ "$(line_count "$case_dir/reads")" = 6 ] || fail 'publication retry read too early'
  drain_and_ack 'parent health check refused' 'could not read transport health' 2

  mode parent ok; mode transport ok
  set_clock 180
  start_watch; pid=$!
  wait_lines "$case_dir/reads" 8 || fail 'first good pair not sampled'
  wait_poll_cycle "$state" "$pid" || fail 'first good pair woke supervision'
  reap "$pid"
  set_clock 240
  start_watch; pid=$!
  wait_for_exit "$pid" 200 || fail 'recovery not surfaced'
  drain_and_ack 'parent health recovered' 'transport health recovered' 2

  mode parent hang
  set_clock 300
  start_watch; pid=$!
  wait_lines "$case_dir/parent.pids" 1 || fail 'cancellation fixture did not start'
  reap "$pid"
  descendants_gone parent

  mode parent refuse; mode transport route
  set_clock 360
  start_watch; pid=$!
  wait_poll_cycle "$state" "$pid" || fail 'first failed pair woke supervision'
  reap "$pid"

  mode parent ok; mode transport hang
  rm -f "$case_dir/transport.pids"
  set_clock 420
  start_watch; pid=$!
  wait_lines "$case_dir/transport.pids" 1 || fail 'cancellation fixture did not reach transport'
  reap "$pid"
  descendants_gone transport
  reads=$(line_count "$case_dir/reads")
  result=$(sample "$home" "$((epoch + 420))") || fail 'could not inspect the interrupted minute'
  check_has "$result" $'due\t'"$((epoch + 480))"
  check_no_edge "$result"
  [ "$(line_count "$case_dir/reads")" = "$reads" ] || fail 'rearm replayed a partially sampled minute'

  mode parent refuse; mode transport route
  set_clock 480
  start_watch; pid=$!
  wait_for_exit "$pid" 200 || fail 'interrupted transport read broke the failure streak'
  [ "$(line_count "$case_dir/reads")" -eq "$((reads + 2))" ] || fail 'next sample did not run both probes'
  result=$(< "$case_dir/wake")
  check_has "$result" 'could not read transport health (route or executable unavailable)'
  [[ "$result" != *'parent health'* ]] || fail 'completed healthy parent read was lost on stop'
  drain_and_ack 'could not read transport health' 'discord-health:transport:' 1

  rm -f "$binding"
  sample "$home" "$((epoch + 540))" >/dev/null || fail 'could not reset write-ahead fixture'
  cp "$case_dir/enabled" "$binding"
  rm -f "$state/.wake-queue.seq"
  mkdir "$state/.wake-queue.seq" || fail 'could not block write-ahead fixture queue'
  for offset in 540 600; do
    set_clock "$offset"
    start_watch; pid=$!
    wait_poll_cycle "$state" "$pid" || fail 'watcher did not complete a failing tick'
    [ ! -s "$case_dir/wake" ] || fail 'unqueued outage surfaced a wake'
    reap "$pid"
  done
  result=$(sample "$home" "$((epoch + 600))") || fail 'could not read pending outage keys'
  parent_outage=$(edge "$result" parent)
  transport_outage=$(edge "$result" transport)
  [[ "$parent_outage" == *:outage && "$transport_outage" == *:outage ]] || fail 'missing pending outages'

  mode parent ok; mode transport ok
  for offset in 660 720; do
    set_clock "$offset"
    start_watch; pid=$!
    wait_poll_cycle "$state" "$pid" || fail 'watcher did not complete a healthy tick'
    [ ! -s "$case_dir/wake" ] || fail 'unqueued recovery surfaced a wake'
    reap "$pid"
  done
  rmdir "$state/.wake-queue.seq"
  start_watch; pid=$!
  wait_for_exit "$pid" 200 || fail 'attempted outages canceled instead of recovering'
  drain_and_ack "${parent_outage%:outage}:recovery" "${transport_outage%:outage}:recovery" 2
  pass 'default-off watch, early tick, rearm, durable queue retry and cancellation'
}

line_count() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else printf 0; fi; }
wait_lines() {
  local n
  for ((n=0; n<200; n++)); do
    [ "$(line_count "$1")" -ge "$2" ] && return 0
    sleep 0.1
  done
  return 1
}
set_clock() { printf '%s\n' "$((epoch + $1))" > "$case_dir/clock.new" && mv "$case_dir/clock.new" "$case_dir/clock"; }
start_watch() {
  watch_bg "$state" "$fakebin" "$case_dir/wake" env FM_HOME="$home" FM_CONFIG_OVERRIDE="$config" FM_BACKEND=tmux FM_WATCH_HANDLING_SUCCESSOR=1
}
drain_and_ack() {
  local rows
  rows=$(FM_HOME="$home" FM_STATE_OVERRIDE="$state" FM_CONFIG_OVERRIDE="$config" "$DRAIN" 2> "$case_dir/drain.err") || fail 'public wake drain failed'
  check_has "$rows" "$1"
  if [ "$#" -eq 3 ]; then
    check_has "$rows" "$2"
    [ "$(grep -c 'discord-health:' <<< "$rows")" -eq "$3" ] || fail 'wrong number of queued Discord check rows'
  fi
  [[ "$rows" != *FAKE_SECRET* ]] || fail 'wake contained raw output'
  FM_HOME="$home" FM_CONFIG_OVERRIDE="$config" ack_stopped_cycle "$state" >/dev/null || fail 'wake ack failed'
}

# These overrides are called by the sourced terminal-wait function.
# shellcheck disable=SC2034,SC2329
run_wait_budget_cases() (
  # This fixture sets its own overrides, independent of the lock fixture.
  # shellcheck disable=SC2031
  export FM_HOME="$home" FM_STATE_OVERRIDE="$state" FM_CONFIG_OVERRIDE="$config"
  # shellcheck source=/dev/null
  . "$WATCH"
  POLL=90
  event_mode=none
  now=1000
  # Record the production terminal wait without running a backend or sleeping.
  date() { printf '%s\n' "$now"; }
  sleep() { actual_sleep=$1; }
  recorded_windows() { [ "$event_mode" = none ] || printf '%s\n' fixture:window; }
  window_backend() { printf '%s\n' rex; }
  window_kind() { printf '%s\n' ship; }
  fm_backend_has_push() { return 0; }
  fm_backend_events_capable() { return 0; }
  watcher_waited() { actual_event=$4; now=$((now + 8)); WATCHER_CAPTURE=; return 2; }
  event_wait_or_sleep
  [ "$actual_sleep" = 90 ] || fail 'off changed the ordinary poll budget'
  DISCORD_HEALTH_DUE=1010
  event_wait_or_sleep
  [ "$actual_sleep" = 10 ] || fail 'sleep not capped at the health deadline'
  event_mode=failure
  event_wait_or_sleep
  [ "$actual_event" = 10 ] || fail 'event wait not capped at the health deadline'
  [ "$actual_sleep" = 2 ] || fail 'event fallback did not recompute the remaining budget'
  pass 'terminal sleep, event wait and fallback respect the health deadline'
)

wait_budget_cases() {
  run_wait_budget_cases || exit "$?"
}

fm_test_run helper_cases watch_cases wait_budget_cases
