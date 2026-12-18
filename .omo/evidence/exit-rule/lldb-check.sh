#!/bin/bash
# Can the debugger of this runner watch a stop of the main run loop? Two ways are
# tried, each with breakpoints on CFRunLoopStop and on the per-mode stop: the
# debugger launches the program itself, and the debugger waits for a process by
# its name while a parent launches it. The second way is what the trace of the
# suite needs, because the suite is launched by swift test.
# Evidence of branch test/evidence-exit-rule; never merges.
set -u
T="${RUNNER_TEMP:-/tmp}"
BIN="$T/exitrule"
xcrun lldb --version 2>&1 | head -n 2
sudo DevToolsSecurity -enable 2>&1 | head -n 1

COMMANDS=(
  -o 'breakpoint set -n CFRunLoopStop'
  -o 'breakpoint set -n _CFRunLoopStopMode'
  -o 'breakpoint command add -o "script import time; print(\"STOP-HIT epoch %.3f\" % time.time())" -o "thread backtrace -c 24" -o "continue" 1'
  -o 'breakpoint command add -o "script import time; print(\"STOP-MODE-HIT epoch %.3f\" % time.time())" -o "thread backtrace -c 24" -o "continue" 2'
  -o 'breakpoint list -b'
)

echo "================ 1. the debugger launches the program: cf-stop-from-main-job ================"
xcrun lldb --batch "${COMMANDS[@]}" -o 'run cf-stop-from-main-job' -- "$BIN" > "$T/lldb-launch.log" 2>&1
echo "lldb (launch) exited $?"
sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' "$T/lldb-launch.log" | grep -v -E '^\s*$' | cut -c1-230 | tail -n 70

echo "================ 2. the debugger waits for the name; a parent launches it: cf-stop-from-detached ================"
( sleep 4; "$BIN" cf-stop-from-detached > "$T/attach-target.log" 2>&1 ) &
TARGET=$!
xcrun lldb --batch -o 'process attach --name exitrule --waitfor' "${COMMANDS[@]}" -o 'continue' > "$T/lldb-attach.log" 2>&1
echo "lldb (attach) exited $?"
wait "$TARGET" 2>/dev/null
echo "---- what the target printed ----"
cut -c1-230 "$T/attach-target.log" | head -n 30
echo "---- what the debugger printed (last 70 lines) ----"
sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' "$T/lldb-attach.log" | grep -v -E '^\s*$' | cut -c1-230 | tail -n 70
