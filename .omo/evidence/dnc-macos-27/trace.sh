#!/bin/bash
# Runs the suite with the debugger attached to the helper that swift test runs the suite with,
# and keeps the trace of every sample.
#   trace.sh alone <samples>   only ExclusionChallengeTests (serialized; its first test is long
#                              and creates its fixture late, so the pid line comes late)
#   trace.sh full <samples>    the whole suite, as the swift test step of the CI runs it
# The guard of the main run loop is off: a death is watched as it happens. The session driver
# is stoptracer.py. The debugger starts first and waits for the pid the helper prints; the
# suite starts after it. The driver attaches, puts its breakpoints at the addresses the helper
# reports, and lets only a stop or a run of the main run loop stop the process (the
# breakpoint of the run loop entry on the main thread only; a stop can come from any
# thread). The debugger stays with the helper at a fork: the fixtures start processes. At
# every hit
# it prints the time, the thread, x0 and x1, whether x0 names the main run loop, and the
# stack. In a sample that prints no result, the last hit of a stop function before the hit at
# exit names the caller. Every line of the output of the suite carries the epoch at which it
# arrived (stamp.py). A sample that ended through the drain never runs its cleanups: what it
# left behind is removed before the next sample (leftovers.sh).
# Evidence of branch test/evidence-dnc-macos-27; never merges.
set -u
T="${RUNNER_TEMP:-/tmp}"
mode="$1"
count="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$T/trace-$mode"
mkdir -p "$OUT"
sudo DevToolsSecurity -enable >/dev/null 2>&1 || true
xcrun lldb --version 2>&1 | head -n 1
cap=600
# A sample that does not end is bounded (round 11): after the watchdog killed the helper, the
# script waits for swift test to return for two more minutes, then removes what the sample
# left behind (a fixture process that inherited the output pipe keeps the pipeline open), and
# kills the pipeline two minutes after that. A debugger that has not left a minute after swift
# test returned is sampled (stuck-<n>.lldb.txt) and then stopped by hand.

ESC=$'\x1b'

for i in $(seq 1 "$count"); do
  log="$OUT/suite-$i.log"
  trace="$OUT/lldb-$i.log"
  cfg="$OUT/session-$i.cfg"
  over="$OUT/sample-$i.over"
  mark="$OUT/done-$i"
  filter=""
  if [ "$mode" = alone ]; then filter=" --filter ExclusionChallengeTests"; fi
  printf 'symbol_log=%s\nattach_pid_from_log=yes\nmax_wait=120\nretry=2\nfirst_wait=1\nmain_loop_only=yes\n' "$log" > "$cfg"
  rm -f "$over" "$OUT/exit-$i.log" "$mark"
  began=$(date -u +%s)
  echo "=== $mode sample $i starts at $(date -u +%H:%M:%SZ) ==="
  # Every setting here is one that both systems have: a command that fails ends the batch,
  # whatever the setting about stopping on an error says. The debugger stays with the helper
  # at a fork (the fixtures start processes).
  STOPTRACER_CONFIG="$cfg" xcrun lldb --batch \
    -o 'settings set interpreter.stop-command-source-on-error false' \
    -o 'settings set symbols.enable-external-lookup false' \
    -o 'settings set target.process.follow-fork-mode parent' \
    -o "command script import $HERE/stoptracer.py" \
    -o 'script stoptracer.session()' > "$trace" 2>&1 &
  debugger=$!
  sleep 0.5
  { OM_EXIT_PROBE_LOG="$OUT/exit-$i.log" swift test --skip-build $filter 2>&1; echo "SWIFT-TEST-EXIT $?"; touch "$mark"; } \
    | python3 -u "$HERE/stamp.py" > "$log" 2>&1 &
  runner=$!
  ( for _ in $(seq 1 $((cap * 2))); do
      [ -e "$over" ] && exit 0
      sleep 0.5
    done
    echo "WATCHDOG $mode sample $i was still running after $cap s; the helper is killed"
    pkill -9 -f swiftpm-testing-helper 2>/dev/null ) &
  watchdog=$!
  # swift test returns by itself, or after the watchdog killed the helper. A return that does
  # not come is bounded (measured on macOS 26, round 10: the job stood for two and a half hours
  # after its watchdog): 120 s after the watchdog fired, what the sample left behind is
  # removed, since a fixture process that inherited the output pipe keeps the pipeline open;
  # four minutes after the watchdog, the pipeline is killed.
  waited=0
  while [ ! -e "$mark" ] && [ "$waited" -lt $((cap * 2 + 480)) ]; do
    sleep 0.5
    waited=$((waited + 1))
    if [ "$waited" -eq $((cap * 2 + 240)) ]; then
      echo "TRACE $mode sample $i: swift test did not return 120 s after the watchdog fired; what the sample left behind is removed"
      bash "$HERE/leftovers.sh" clear
    fi
  done
  if [ ! -e "$mark" ]; then
    echo "TRACE $mode sample $i: swift test was still running four minutes after the watchdog fired; the pipeline is killed"
    kill -9 "$runner" 2>/dev/null
  fi
  touch "$over"
  kill "$watchdog" 2>/dev/null
  wait "$watchdog" 2>/dev/null
  for _ in $(seq 1 120); do
    kill -0 "$debugger" 2>/dev/null || break
    sleep 0.5
  done
  if kill -0 "$debugger" 2>/dev/null; then
    # Where the debugger stood: the stacks of its threads, taken before it is stopped. A
    # debugger that has not left is one stuck in a single call. The sampling is bounded like
    # everything else here, since it may wait for a permission that a runner cannot give.
    sample "$debugger" 2 -file "$OUT/stuck-$i.lldb.txt" >/dev/null 2>&1 &
    sampler=$!
    for _ in $(seq 1 30); do
      kill -0 "$sampler" 2>/dev/null || break
      sleep 0.5
    done
    kill -9 "$sampler" 2>/dev/null
    kill "$debugger" 2>/dev/null
    for _ in $(seq 1 20); do
      kill -0 "$debugger" 2>/dev/null || break
      sleep 0.5
    done
    if kill -0 "$debugger" 2>/dev/null; then
      pkill -9 -P "$debugger" 2>/dev/null
      kill -9 "$debugger" 2>/dev/null
    fi
    echo "the debugger had not left 60 s after swift test returned; where it stood is in stuck-$i.lldb.txt, and it was stopped by hand"
  fi
  wait "$debugger" 2>/dev/null
  results=$(grep -c 'Test run with' "$log" || true)
  armed=$(grep -c 'TRACE armed at' "$trace" || true)
  stops=$(grep -c -E '^TRACE STOP number' "$trace" || true)
  runs=$(grep -c -E '^TRACE RUN number' "$trace" || true)
  exits=$(grep -c -E '^TRACE EXIT number' "$trace" || true)
  errors=$(grep -c -E 'Traceback|^TRACE error|did not succeed|^TRACE no ' "$trace" || true)
  dead=no
  if [ -f "$OUT/exit-$i.log" ] && grep -q 'swift_task_asyncMainDrainQueue' "$OUT/exit-$i.log"; then dead=YES; fi
  left=$(bash "$HERE/leftovers.sh" count)
  echo "TRACE-SUMMARY $mode sample $i: $(( $(date -u +%s) - began )) s | result lines $results | left through the drain $dead | session armed $armed | hits: stop $stops, run $runs, exit $exits | driver errors $errors | left behind: processes ${left% *} roots ${left#* } | attach $(grep -E 'TRACE the attach command returned' "$trace" | sed -E 's/.*after //')"
  grep 'SWIFT-TEST-EXIT' "$log" | cut -c1-60 || true
  grep -E '^TRACE the process ended|^WATCHDOG|the debugger had not left' "$trace" | cut -c1-240 || true
  if [ "$dead" = YES ] || [ "${left% *}" != 0 ] || [ "${left#* }" != 0 ]; then
    bash "$HERE/leftovers.sh" clear
  fi
  if [ "$results" = 0 ] || [ "$dead" = YES ]; then
    echo "=== $mode sample $i: every hit of a stop function, then the hit at exit (without the hits of the run entry) ==="
    sed -E "s/${ESC}\\[[0-9;]*[A-Za-z]//g" "$trace" | awk '/^TRACE / { skip = ($0 ~ /^TRACE RUN number/) ? 1 : 0 } !skip { print }' | cut -c1-230 | tail -n 420
    echo "--- the exit probe of this sample ---"
    if [ -f "$OUT/exit-$i.log" ]; then cut -c1-230 "$OUT/exit-$i.log" | head -n 24; else echo "(no exit probe file: the process did not leave through exit())"; fi
  fi
  echo "=== $mode sample $i ends at $(date -u +%H:%M:%SZ) ==="
done
