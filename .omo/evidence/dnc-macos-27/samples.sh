#!/bin/bash
# Runs the whole suite N times without the debugger, in two phases, and keeps every log.
#   samples.sh <plain samples> <kept samples>
# plain: as the swift test step of the CI runs it.
# kept: with OM_KEEPER=on, so that the guard of the main run loop is armed in the first
#       fixture of the process. When the base run loop of the main thread returns, the guard
#       runs it again and writes KEEPER, and the sample goes on to its real end. The real end
#       needs no release of the guard: exit() is called from the main task itself when the
#       run is over (round 9: eleven frames of a living sample, against the drain's stack of
#       a dead one). OM_KEEPER_TRACE=on makes the guard write KEEPER-TRACE for every return
#       of a run loop of the default mode, with the number of run loop invocations on the
#       stack (two or more when a nested run loop returns), and once the stack at the moment
#       it acts.
# Every line carries the epoch at which it arrived (stamp.py). After a sample that ended
# through the drain the fixture processes and roots it left behind are removed.
# A sample that prints no result line is printed with its exit probe.
# Evidence of branch test/evidence-dnc-macos-27; never merges.
set -u
plain="${1:?how many plain samples}"
kept="${2:?how many kept samples}"
T="${RUNNER_TEMP:-/tmp}"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$T/samples"
mkdir -p "$OUT"
cap=600
export NSUNBUFFEREDIO=YES

for phase in plain kept; do
  if [ "$phase" = plain ]; then number="$plain"; else number="$kept"; fi
  for i in $(seq 1 "$number"); do
    log="$OUT/$phase-$i.log"
    exitlog="$OUT/$phase-$i.exit.log"
    over="$OUT/$phase-$i.over"
    rm -f "$over" "$exitlog"
    began=$(date -u +%s)
    echo "=== $phase sample $i starts at $(date -u +%H:%M:%SZ) ==="
    unset OM_KEEPER OM_KEEPER_TRACE
    if [ "$phase" = kept ]; then export OM_KEEPER=on OM_KEEPER_TRACE=on; fi
    { OM_EXIT_PROBE_LOG="$exitlog" swift test --skip-build 2>&1; echo "SWIFT-TEST-EXIT $?"; } \
      | python3 -u "$HERE/stamp.py" > "$log" 2>&1 &
    runner=$!
    ( for _ in $(seq 1 $((cap * 2))); do
        [ -e "$over" ] && exit 0
        sleep 0.5
      done
      echo "WATCHDOG $phase sample $i was still running after $cap s; the helper is killed"
      pkill -9 -f swiftpm-testing-helper 2>/dev/null ) &
    watchdog=$!
    wait "$runner"
    touch "$over"
    kill "$watchdog" 2>/dev/null
    wait "$watchdog" 2>/dev/null
    unset OM_KEEPER OM_KEEPER_TRACE
    code=$(sed -nE 's/^[0-9.]+ SWIFT-TEST-EXIT ([0-9]+)$/\1/p' "$log" | tail -n 1)
    results=$(grep -c 'Test run with' "$log" || true)
    keepers=$(grep -c 'KEEPER the main run loop returned' "$log" || true)
    traces=$(grep -c 'KEEPER-TRACE a run loop' "$log" || true)
    dead=no
    if [ -f "$exitlog" ] && grep -q 'swift_task_asyncMainDrainQueue' "$exitlog"; then dead=YES; fi
    left=$(bash "$HERE/leftovers.sh" count)
    echo "SAMPLE $phase $i: $(( $(date -u +%s) - began )) s | swift test exited ${code:-none} | result lines $results | left through the drain $dead | keeper lines $keepers | guard told of $traces return(s) | left behind: processes ${left% *} roots ${left#* }"
    grep -E 'KEEPER the main run loop returned|WATCHDOG' "$log" | cut -c1-220 | head -n 8
    if [ "$keepers" != 0 ]; then
      echo "--- what the guard was told before it acted, and the stack at that moment ---"
      grep -E 'KEEPER-TRACE' "$log" | cut -c1-230 | head -n 70
    fi
    if [ "$dead" = YES ] || [ "${left% *}" != 0 ] || [ "${left#* }" != 0 ]; then
      bash "$HERE/leftovers.sh" clear
    fi
    if [ "$results" = 0 ]; then
      echo "=== $phase sample $i printed no result: the exit probe ==="
      if [ -f "$exitlog" ]; then cut -c1-230 "$exitlog" | head -n 24; else echo "(no exit probe file: the process did not leave through exit())"; fi
      tail -n 6 "$log" | cut -c1-200
    fi
    echo "=== $phase sample $i ends at $(date -u +%H:%M:%SZ) ==="
  done
done
