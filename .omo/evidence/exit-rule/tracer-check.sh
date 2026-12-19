#!/bin/bash
# Does a breakpoint hit when it stands at the address the process itself reports, in the two
# ways the trace of the suite needs: the debugger launches the program, and the debugger
# attaches to a process that a parent launched, by the pid the process prints. Four sessions:
#   launch        cf-stop-from-detached: every stop and run is reported, and the debugger's
#                 own breakpoints stand alongside for comparison
#   natural       idle: the program ends on its own. The stop that ends the main run loop at
#                 a natural end is what a death has to be told apart from.
#   attach        cf-stop-from-detached, the stop 3.5 s in
#   attach-main   cf-stop-mode-from-detached, 3.5 s in; only the main run loop stops the process
# In the attach sessions the debugger starts first and waits for the pid line; the program
# starts 0.5 s later, so the attach is to a process that is already running.
# The step is red when a session printed no hit of a stop function or no hit of exit, or did
# not see the end of the process, or reported an error. A green step means the tracer traced.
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

# session <name> <launch|attach> <case> <first wait in seconds> <delay of the stop in seconds> [key=value ...]
session() {
  # Two statements: bash 3.2 expands every value of one local line before it assigns.
  local name="$1" mode="$2" case_name="$3" wait="$4" delay="$5"
  local cfg="$A/$name.cfg" debugger
  {
    echo "symbol_log=$A/$name-target.log"
    echo "first_wait=$wait"
    echo "retry=1"
    echo "max_wait=8"
    shift 5
    for line in "$@"; do
      echo "$line"
    done
    if [ "$mode" = launch ]; then
      echo "exe=$BIN"
      echo "argv=[\"$case_name\"]"
      echo "stdout_path=$A/$name-target.log"
    else
      echo "attach_pid_from_log=yes"
    fi
  } > "$cfg"
  echo "================ $name: $mode, $case_name, the stop $delay s in ================"
  STOPTRACER_CONFIG="$cfg" xcrun lldb --batch \
    -o 'settings set interpreter.stop-command-source-on-error false' \
    -o "command script import $HERE/stoptracer.py" \
    -o 'script stoptracer.session()' > "$A/$name-lldb.log" 2>&1 &
  debugger=$!
  if [ "$mode" = attach ]; then
    ( sleep 0.5; EXITRULE_STOP_DELAY="$delay" "$BIN" "$case_name" > "$A/$name-target.log" 2>&1 ) &
  fi
  for _ in $(seq 1 400); do
    kill -0 "$debugger" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$debugger" 2>/dev/null; then
    kill "$debugger" 2>/dev/null
    echo "the debugger had not left after 40 s; it was stopped by hand"
  fi
  wait "$debugger" 2>/dev/null
  pkill -f "$BIN $case_name" 2>/dev/null || true
  echo "---- what the program said about itself, and how it ended ----"
  grep -E 'STOP-TRACE|SURVIVED|EXIT-PROBE the process' "$A/$name-target.log" | cut -c1-200
  echo "---- what the debugger printed ----"
  sed -E "s/${ESC}\[[0-9;]*[A-Za-z]//g" "$A/$name-lldb.log" | cut -c1-240 | head -n 330
  stops=$(grep -c -E '^TRACE STOP number' "$A/$name-lldb.log" || true)
  exits=$(grep -c -E '^TRACE EXIT number' "$A/$name-lldb.log" || true)
  runs=$(grep -c -E '^TRACE RUN number' "$A/$name-lldb.log" || true)
  ended=$(grep -c -E '^TRACE the process ended' "$A/$name-lldb.log" || true)
  errors=$(grep -c -E 'Traceback|^TRACE error|did not succeed|^TRACE no ' "$A/$name-lldb.log" || true)
  echo "VERDICT $name: hits of a stop function $stops | hits of exit $exits | hits of the run entry $runs | saw the end of the process $ended | errors $errors"
  if [ "$stops" -lt 1 ] || [ "$exits" -lt 1 ] || [ "$ended" -ne 1 ] || [ "$errors" -ne 0 ]; then
    echo "FAILED: the session $name did not trace"
    failed=1
  fi
}

session launch launch cf-stop-from-detached 0.5 1 by_name=yes
session natural launch idle 0.5 1 by_name=yes
session attach attach cf-stop-from-detached 1 3.5
session attach-main attach cf-stop-mode-from-detached 1 3.5 main_loop_only=yes
echo "================ the check is $( [ "$failed" = 0 ] && echo green || echo RED ) ================"
exit "$failed"
