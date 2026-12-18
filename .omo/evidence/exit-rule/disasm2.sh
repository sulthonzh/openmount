#!/bin/bash
# Prints, for the slice the system libraries carry, the code of the path that ends
# a dead sample: the drain's implementation (the callee of the entry at its offset
# 88), the exit right before swift_createDefaultExecutorsOnce, the bridge to
# dispatch, the run() of both main executors, and libdispatch's main queue drain.
# Evidence of branch test/evidence-exit-rule; never merges.
set -u
T="${RUNNER_TEMP:-/tmp}"
export LC_ALL=C
CONC=/usr/lib/swift/libswift_Concurrency.dylib
DISP=/usr/lib/system/libdispatch.dylib

# dump_from <arch-or-dash> <dylib> <symbol> <outfile>
dump_from() {
  if [ "$1" = - ]; then
    xcrun otool -tV -p "$3" "$2" > "$4" 2> "$4.err"
  else
    xcrun otool -tV -arch "$1" -p "$3" "$2" > "$4" 2> "$4.err"
  fi
}

# show <arch-or-dash> <dylib> <label that otool must print on its first line> <id> <lines> <candidate names...>
show() {
  local arch="$1" lib="$2" label="$3" id="$4" limit="$5"
  shift 5
  local out="$T/fn-$arch-$id.txt" body="$T/fn-$arch-$id.body.txt" symbol tried=""
  for symbol in "$@"; do
    tried="$tried $symbol"
    dump_from "$arch" "$lib" "$symbol" "$out"
    if [ "$(grep -m 1 -E ':$' "$out" 2>/dev/null)" = "$label" ]; then break; fi
    symbol=""
  done
  if [ -z "$symbol" ]; then
    echo "---- [$arch] $label not dumped; tried:$tried | otool said: $(head -c 200 "$out.err" 2>/dev/null | tr '\n' ' ')"
    return
  fi
  awk '/:$/ { if (started) exit; started = 1; print; next } started && /^[0-9a-f]{9,16}[[:space:]]/ { print }' "$out" > "$body"
  echo "---- [$arch] $(head -n 1 "$body") | asked as $symbol | $(grep -c -E '^[0-9a-f]{9,16}[[:space:]]' "$body") instructions ----"
  cut -c1-190 "$body" | head -n "$limit"
}

echo "== ProductVersion $(sw_vers -productVersion) | build $(sw_vers -buildVersion)"
echo "== what nm says about the concurrency library (first lines):"
xcrun nm -n "$CONC" 2>&1 | head -n 3
echo "== what nm finds for the names of the path:"
xcrun nm -n "$CONC" 2>&1 | grep -E 'swift_exit|asyncMainDrainQueue|swift_dispatchMain|MainExecutorC3run|MainExecutorC4stop' | head -n 20

for arch in default arm64; do
  if [ "$arch" = default ]; then A=-; else A="$arch"; fi
  echo "================ libswift_Concurrency, slice $arch ================"
  show "$A" "$CONC" '__swift_exit:' c1 12 '__swift_exit' '_swift_exit'
  show "$A" "$CONC" '_swift_task_asyncMainDrainQueueImpl:' c2 110 '_swift_task_asyncMainDrainQueueImpl' '__swift_task_asyncMainDrainQueueImpl'
  show "$A" "$CONC" '_swift_dispatchMain:' c3 14 '_swift_dispatchMain' '__swift_dispatchMain'
  show "$A" "$CONC" '_$s10_Concurrency15CFMainExecutorC3runyyKF:' c4 45 '$s10_Concurrency15CFMainExecutorC3runyyKF' '_$s10_Concurrency15CFMainExecutorC3runyyKF'
  show "$A" "$CONC" '_$s10_Concurrency19DispatchMainExecutorC3runyyKF:' c5 45 '$s10_Concurrency19DispatchMainExecutorC3runyyKF' '_$s10_Concurrency19DispatchMainExecutorC3runyyKF'
  show "$A" "$CONC" '_$s10_Concurrency15CFMainExecutorC4stopyyF:' c6 30 '$s10_Concurrency15CFMainExecutorC4stopyyF' '_$s10_Concurrency15CFMainExecutorC4stopyyF'
done

echo "================ libdispatch ================"
show - "$DISP" '__dispatch_main_queue_drain:' d1 300 '__dispatch_main_queue_drain' '___dispatch_main_queue_drain'
show - "$DISP" '__dispatch_main_queue_callback_4CF:' d2 80 '__dispatch_main_queue_callback_4CF' '___dispatch_main_queue_callback_4CF'
