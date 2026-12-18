#!/bin/bash
# Prints two functions of the system's own libraries, as this system ships them:
# the entry the main function of an async main program calls, and libdispatch's
# dispatch_main. Evidence of branch test/evidence-exit-rule; never merges.
set -u
T="${RUNNER_TEMP:-/tmp}"
export LC_ALL=C

by_otool() { # by_otool <dylib> <symbol> <lines> <out>
  local tries
  for tries in "$2" "_$2"; do
    xcrun otool -tV -arch arm64 -p "$tries" "$1" > "$T/otool.tmp" 2>&1
    if [ "$(grep -c -E '^[0-9a-f]{16}' "$T/otool.tmp")" -gt 3 ]; then
      head -n "$3" "$T/otool.tmp" > "$T/$4"
      return 0
    fi
  done
  return 1
}

by_dyld_info() { # by_dyld_info <dylib> <symbol> <lines> <out>
  xcrun dyld_info -disassemble -arch arm64 "$1" 2>/dev/null \
    | awk -v want="$2" '$1 == want || $1 == want ":" || $1 == "_" want || $1 == "_" want ":" { found = 1 } found { print; n++ } n >= 2000 { exit }' \
    | head -n "$3" > "$T/$4"
  [ -s "$T/$4" ]
}

dump() { # dump <dylib> <symbol> <lines> <out>
  if by_otool "$@"; then
    echo "$2: otool, $(wc -l < "$T/$4" | tr -d ' ') lines"
  elif by_dyld_info "$@"; then
    echo "$2: dyld_info, $(wc -l < "$T/$4" | tr -d ' ') lines"
  else
    echo "$2: NOT FOUND in $1" | tee "$T/$4"
  fi
}

echo "== ProductVersion $(sw_vers -productVersion) | $(swift --version 2>&1 | head -n 1)"
dump /usr/lib/swift/libswift_Concurrency.dylib swift_task_asyncMainDrainQueue 120 disasm-swift_task_asyncMainDrainQueue.txt
dump /usr/lib/swift/libswift_Concurrency.dylib swift_createDefaultExecutorsOnce 12 disasm-swift_createDefaultExecutorsOnce.txt
dump /usr/lib/system/libdispatch.dylib dispatch_main 200 disasm-dispatch_main.txt
for f in disasm-swift_task_asyncMainDrainQueue.txt disasm-swift_createDefaultExecutorsOnce.txt disasm-dispatch_main.txt; do
  echo "-- $f --"
  cut -c1-200 "$T/$f" | head -n "${1:-60}"
done
