#!/bin/bash
# Does a breakpoint hit when it stands at the address the process itself reports, the way
# the trace of the suite needs it: the debugger waits for the pid the process prints and
# attaches to the running process. Three sessions:
#   stop         cf-stop-from-detached, the stop 3.5 s in: one hit of CFRunLoopStop with x0
#                naming the main run loop, then the hit at exit called from the drain
#   stop-mode    cf-stop-mode-from-detached, 3.5 s in; only the main run loop stops the process
#   natural      idle, a window of 12 s: the program ends on its own. No stop at all: exit is
#                called from the task while the run loop is still running under it. A death
#                has to be told apart from this, so a hit of a stop function here is a fault.
# In every session the debugger starts first and waits for the pid line; the program starts
# 0.5 s later. The step is red when a session does not show exactly that, did not see the
# end of the process, or reported an error. A green step means the tracer traced.
# The second and the third session turn the external lookup of symbols off, to measure what
# it costs in the attach.
# Evidence of branch test/evidence-exit-rule; never merges.
set -u
T="${RUNNER_TEMP:-/tmp}"
BIN="$T/exitrule"
HERE="$(cd "$(dirname "$0")" && pwd)"
A="$T/tracer-check"
mkdir -p "$A"
sudo DevToolsSecurity -enable >/dev/null 2>&1 || true
xcrun lldb --version 2>&1 | head -n 1
failed=0
ESC=$'\x1b'

# session <name> <case> <delay of the stop in seconds> <extra config, or none> [no-lookup]
# A natural end needs no stop: <delay of the stop> is the length of the idle window then.
session() {
  local name="$1" case_name="$2" delay="$3" extra="$4"
  local cfg="$A/$name.cfg" debugger options=0
  {
    echo "symbol_log=$A/$name-target.log"
    echo "retry=2"
    echo "max_wait=20"
    echo "attach_pid_from_log=yes"
    if [ "$extra" != none ]; then
      echo "$extra"
    fi
  } > "$cfg"
  if [ "${5:-}" = no-lookup ]; then options=1; fi
  echo "================ $name: $case_name, the stop or the window $delay s ================"
  if [ "$options" = 1 ]; then
    STOPTRACER_CONFIG="$cfg" xcrun lldb --batch \
      -o 'settings set symbols.enable-external-lookup false' \
      -o 'settings set interpreter.stop-command-source-on-error false' \
      -o "command script import $HERE/stoptracer.py" \
      -o 'script stoptracer.session()' > "$A/$name-lldb.log" 2>&1 &
  else
    STOPTRACER_CONFIG="$cfg" xcrun lldb --batch \
      -o 'settings set interpreter.stop-command-source-on-error false' \
      -o "command script import $HERE/stoptracer.py" \
      -o 'script stoptracer.session()' > "$A/$name-lldb.log" 2>&1 &
  fi
  debugger=$!
  ( sleep 0.5; EXITRULE_STOP_DELAY="$delay" EXITRULE_IDLE_DELAY="$delay" "$BIN" "$case_name" > "$A/$name-target.log" 2>&1 ) &
  for _ in $(seq 1 500); do
    kill -0 "$debugger" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$debugger" 2>/dev/null; then
    kill "$debugger" 2>/dev/null
    echo "the debugger had not left after 50 s; it was stopped by hand"
  fi
  wait "$debugger" 2>/dev/null
  pkill -f "$BIN $case_name" 2>/dev/null || true
  echo "---- what the program said about itself, and how it ended ----"
  grep -E 'STOP-TRACE-(MAINLOOP|PID)|SURVIVED|EXIT-PROBE the process' "$A/$name-target.log" | cut -c1-160
  echo "---- what the debugger printed (without the instructions at each stop) ----"
  sed -E "s/${ESC}\\[[0-9;]*[A-Za-z]//g" "$A/$name-lldb.log" | grep -v -E '^(    0x|corefoundation`|libsystem_c.dylib`|libsystem_kernel.dylib`)' | cut -c1-230 | head -n 330
  # The counts are not local: verdict() reads them. Counting a zero makes grep return 1.
  V_stops=$(grep -c -E '^TRACE STOP number' "$A/$name-lldb.log" || true)
  V_exits=$(grep -c -E '^TRACE EXIT number' "$A/$name-lldb.log" || true)
  V_runs=$(grep -c -E '^TRACE RUN number' "$A/$name-lldb.log" || true)
  V_ended=$(grep -c -E '^TRACE the process ended' "$A/$name-lldb.log" || true)
  V_errors=$(grep -c -E 'Traceback|^TRACE error|did not succeed|^TRACE no ' "$A/$name-lldb.log" || true)
  V_drain=$(grep -c -E '^      frame 2: libswift_Concurrency .*swift_task_asyncMainDrainQueue' "$A/$name-lldb.log" || true)
  echo "VERDICT $name: hits of a stop function $V_stops | hits of exit $V_exits | hits of the run entry $V_runs | exits called from the drain $V_drain | saw the end of the process $V_ended | errors $V_errors | attach $(grep -E 'TRACE the attach command returned' "$A/$name-lldb.log" | sed -E 's/.*after //')"
}

# verdict <name> <hits of a stop function expected> <exits called from the drain expected>
verdict() {
  if [ "$V_stops" -ne "$2" ] || [ "$V_exits" -lt 1 ] || [ "$V_drain" -ne "$3" ] || [ "$V_ended" -ne 1 ] || [ "$V_errors" -ne 0 ]; then
    echo "FAILED: the session $1 did not trace as expected (expected: $2 hit(s) of a stop function, $3 exit called from the drain)"
    failed=1
  fi
}

session stop cf-stop-from-detached 3.5 none
verdict stop 1 1
session stop-mode cf-stop-mode-from-detached 3.5 main_loop_only=yes no-lookup
verdict stop-mode 1 1
session natural idle 12 main_loop_only=yes no-lookup
verdict natural 0 0
echo "================ the check is $( [ "$failed" = 0 ] && echo green || echo RED ) ================"
exit "$failed"
