#!/bin/bash
# Does a breakpoint hit when it stands at the address the process itself reports, in the
# two ways the trace of the suite needs: the debugger launches the program, and the
# debugger waits for a process by its name while a parent launches it. For comparison
# every breakpoint is also set the way the debugger looks a function up; none of those
# was hit in run 50414787439.
# The program prints its STOP-TRACE-SYMBOL lines first thing; the session driver of
# stoptracer.py interrupts the process after the wait given, arms, and follows it.
# In the attach sessions the debugger starts first and waits; the program starts 1.5 s
# later, so that the wait is for a process that is launched while the debugger waits.
# Evidence of branch test/evidence-exit-rule; never merges.
set -u
T="${RUNNER_TEMP:-/tmp}"
BIN="$T/exitrule"
HERE="$(cd "$(dirname "$0")" && pwd)"
A="$T/tracer-check"
mkdir -p "$A"
sudo DevToolsSecurity -enable >/dev/null 2>&1 || true
xcrun lldb --version 2>&1 | head -n 1

# session <name> <launch|attach> <case> <first wait in seconds>
session() {
  # Two statements: bash 3.2 expands every value of one local line before it assigns.
  local name="$1" mode="$2" case_name="$3" wait="$4" debugger i
  local cfg="$A/$name.cfg"
  {
    echo "symbol_log=$A/$name-target.log"
    echo "first_wait=$wait"
    echo "retry=1"
    echo "max_wait=8"
    echo "by_name=yes"
    if [ "$mode" = attach ]; then
      echo "attach_name=exitrule"
    else
      echo "exe=$BIN"
      echo "argv=[\"$case_name\"]"
      echo "stdout_path=$A/$name-target.log"
    fi
  } > "$cfg"
  echo "================ $name: $mode, $case_name ================"
  STOPTRACER_CONFIG="$cfg" xcrun lldb --batch \
    -o 'settings set interpreter.stop-command-source-on-error false' \
    -o "command script import $HERE/stoptracer.py" \
    -o 'script stoptracer.session()' > "$A/$name-lldb.log" 2>&1 &
  debugger=$!
  if [ "$mode" = attach ]; then
    ( sleep 1.5; "$BIN" "$case_name" > "$A/$name-target.log" 2>&1 ) &
  fi
  for i in $(seq 1 400); do
    kill -0 "$debugger" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$debugger" 2>/dev/null; then
    kill "$debugger" 2>/dev/null
    echo "the debugger had not left after 40 s; it was stopped by hand"
  fi
  wait "$debugger" 2>/dev/null
  echo "lldb left at $(date -u +%H:%M:%SZ)"
  echo "---- what the program said about its symbols ----"
  grep 'STOP-TRACE-SYMBOL' "$A/$name-target.log" | cut -c1-230
  echo "---- how the program ended (its last lines without the stack) ----"
  grep -v -E '^   [0-9]+ |STOP-TRACE-SYMBOL' "$A/$name-target.log" | tail -n 3 | cut -c1-200
  echo "---- what the debugger printed ----"
  sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' "$A/$name-lldb.log" | cut -c1-240 | head -n 170
}

session launch launch cf-stop-from-detached 0.5
session attach attach cf-stop-from-detached 0.7
session attach-mode attach cf-stop-mode-from-detached 0.7
