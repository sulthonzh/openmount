#!/bin/bash
# Prints, as the system ships them, the functions of the path that ends a dead
# sample: the drain's implementation (the callee of the entry at its offset 88),
# the exit right before swift_createDefaultExecutorsOnce, the bridge to dispatch,
# the run() of both main executors, and libdispatch's main queue drain. The text
# of each library is disassembled once with dyld_info, which reads the shared
# cache, and each function is cut out by its label.
# Evidence of branch test/evidence-exit-rule; never merges.
set -u
T="${RUNNER_TEMP:-/tmp}"
export LC_ALL=C
CONC=/usr/lib/swift/libswift_Concurrency.dylib
DISP=/usr/lib/system/libdispatch.dylib

# disassembly_of <dylib> <cache file>
disassembly_of() {
  if [ ! -s "$2" ]; then
    xcrun dyld_info -disassemble "$1" > "$2" 2> "$2.err" || true
    echo "dyld_info -disassemble $1: $(wc -l < "$2" | tr -d ' ') lines, $(grep -c -E ':$' "$2") labels | $(head -c 200 "$2.err" | tr '\n' ' ')"
  fi
}

# show <cache file> <label> <lines> <key to look for when the label is missing>
show() {
  local out="$T/fn-$2.txt" n
  echo "$2" | tr -c 'A-Za-z0-9._$' '_' > /dev/null
  out="$T/fn-$(echo "$2" | tr -c 'A-Za-z0-9._$' '_').txt"
  awk -v label="$2" '$0 == label { on = 1; print; next } on && /:$/ { exit } on && /^0x[0-9a-f]+[[:space:]]/ { print }' "$1" > "$out"
  n=$(grep -c -E '^0x[0-9a-f]+[[:space:]]' "$out")
  if [ "$n" = 0 ]; then
    echo "---- $2: no such label. Labels that contain $4:"
    grep -E ":$" "$1" | grep -F -- "$4" | head -n 6 | cut -c1-200
    return
  fi
  echo "---- $(head -n 1 "$out") | $n instructions ----"
  cut -c1-190 "$out" | head -n "$3"
}

echo "== ProductVersion $(sw_vers -productVersion) | build $(sw_vers -buildVersion)"
echo "================ libswift_Concurrency ================"
disassembly_of "$CONC" "$T/concurrency.txt"
show "$T/concurrency.txt" '__swift_exit:' 14 'swift_exit'
show "$T/concurrency.txt" '_swift_task_asyncMainDrainQueueImpl:' 110 'asyncMainDrainQueueImpl'
show "$T/concurrency.txt" '_swift_dispatchMain:' 16 'swift_dispatchMain'
show "$T/concurrency.txt" '_$s10_Concurrency15CFMainExecutorC3runyyKF:' 45 'CFMainExecutorC3run'
show "$T/concurrency.txt" '_$s10_Concurrency19DispatchMainExecutorC3runyyKF:' 45 'DispatchMainExecutorC3run'
show "$T/concurrency.txt" '_$s10_Concurrency15CFMainExecutorC4stopyyF:' 30 'CFMainExecutorC4stop'
echo "================ libdispatch ================"
disassembly_of "$DISP" "$T/libdispatch.txt"
show "$T/libdispatch.txt" '__dispatch_main_queue_drain:' 320 '_dispatch_main_queue_drain:'
show "$T/libdispatch.txt" '__dispatch_main_queue_callback_4CF:' 80 '_dispatch_main_queue_callback_4CF:'
