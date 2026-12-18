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

# symbols <arch-or-dash> <dylib> <extended regular expression>
symbols() {
  if [ "$1" = - ]; then
    xcrun nm -n "$2" 2>/dev/null
  else
    xcrun nm -arch "$1" -n "$2" 2>/dev/null
  fi | awk -v pattern="$3" 'NF >= 3 && $3 ~ pattern { print $3 }'
}

# show <arch-or-dash> <dylib> <symbol> <id> <lines>
show() {
  local arch="$1" lib="$2" symbol="$3" id="$4" limit="$5"
  local out="$T/fn-$arch-$id.txt" body="$T/fn-$arch-$id.body.txt"
  dump_from "$arch" "$lib" "$symbol" "$out"
  if [ ! -s "$out" ] || ! head -n 1 "$out" | grep -q -E ':$'; then
    echo "---- [$arch] $symbol: no dump ($(head -c 200 "$out.err" 2>/dev/null | tr '\n' ' '))"
    return
  fi
  awk 'NR == 1 { print; next } /:$/ { exit } /^[0-9a-f]{9,16}[[:space:]]/ { print }' "$out" > "$body"
  echo "---- [$arch] $(head -n 1 "$body") | $(grep -c -E '^[0-9a-f]{9,16}[[:space:]]' "$body") instructions | nm name $symbol ----"
  cut -c1-190 "$body" | head -n "$limit"
}

echo "== ProductVersion $(sw_vers -productVersion) | build $(sw_vers -buildVersion)"
for arch in default arm64; do
  if [ "$arch" = default ]; then A=-; else A="$arch"; fi
  echo "================ libswift_Concurrency, slice $arch ================"
  names=$(symbols "$A" "$CONC" '^_+swift_(exit|dispatchMain|task_asyncMainDrainQueueImpl|task_asyncMainDrainQueue|createDefaultExecutorsOnce)$|^\$s.*MainExecutorC3run.*$|^\$s.*MainExecutorC4stop.*$')
  if [ -z "$names" ]; then
    echo "[$arch] nm gave none of the names"
    continue
  fi
  i=0
  for name in $names; do
    i=$((i + 1))
    case "$name" in
      *MainExecutor*) lines=45 ;;
      *) lines=100 ;;
    esac
    show "$A" "$CONC" "$name" "c$i" "$lines"
  done
done

echo "================ libdispatch ================"
names=$(symbols - "$DISP" '^_+(dispatch_main|_dispatch_main_queue_drain|_dispatch_main_queue_callback_4CF)$')
i=0
for name in $names; do
  i=$((i + 1))
  show - "$DISP" "$name" "d$i" 260
done
