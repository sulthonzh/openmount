#!/bin/bash
# Prints the code of the path that ends a dead sample as this system ships it. The text
# comes from the test helper that was just built: the debugger disassembles the file, no
# process runs. The functions are the entry of the drain, the drain's implementation,
# the exit, the bridge to dispatch, and the run() and stop() of the main executor that
# CoreFoundation backs. The names of the last two are the local symbols of the Swift
# runtime library; when a system has other names for them the line says so.
# dyld_info named one call target for two different thunks (run 50414404491), so its
# text is not used.
# Usage: dump-path.sh <the test helper>
# Evidence of branch test/evidence-dnc-macos-27; never merges.
set -u
HELPER="${1:?the path of the test helper}"
export LC_ALL=C
xcrun lldb --version 2>&1 | head -n 1
xcrun lldb --batch \
  -o 'settings set interpreter.stop-command-source-on-error false' \
  -o 'disassemble -n swift_task_asyncMainDrainQueue -c 40' \
  -o 'disassemble -n _swift_task_asyncMainDrainQueueImpl -c 70' \
  -o 'disassemble -n _swift_exit -c 8' \
  -o 'disassemble -n _swift_dispatchMain -c 8' \
  -o "disassemble -n '\$ss14CFMainExecutorC3runyyKF' -c 40" \
  -o "disassemble -n '\$ss20DispatchMainExecutorC3runyyKF' -c 40" \
  -o "disassemble -n '\$ss14CFMainExecutorC4stopyyF' -c 30" \
  -o "disassemble -n '\$s10_Concurrency15CFMainExecutorC3runyyKF' -c 40" \
  -o "disassemble -n '\$s10_Concurrency19DispatchMainExecutorC3runyyKF' -c 40" \
  -o "disassemble -n '\$s10_Concurrency15CFMainExecutorC4stopyyF' -c 30" \
  -o 'disassemble -n CFRunLoopStop -c 24' \
  -o 'disassemble -n _CFRunLoopStopMode -c 30' \
  "$HELPER" 2>&1 | sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' | cut -c1-200
