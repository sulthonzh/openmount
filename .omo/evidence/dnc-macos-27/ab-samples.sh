#!/bin/bash
# N plain samples of the whole suite in one process, exactly as the swift test step of the
# CI workflow runs it. Nothing is armed and no file of the variant is altered: a sample that
# ends without a result line is known by its output alone (swift test exits 0 on such a
# sample, which is the defect under study).
#
# Usage: ab-samples.sh <label> <count>
#
# Every sample log is kept. A sample that ends without a result line is printed with its
# last lines, and what it left behind on the runner is removed before the next sample
# (leftovers.sh), since such a sample never runs its cleanups.
# Evidence of branch test/evidence-dnc-macos-27; never merges.
set -u
label="$1"
count="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
T="${RUNNER_TEMP:-/tmp}"
OUT="$T/ab-$label"
mkdir -p "$OUT"
cap=600
dead=0

for i in $(seq 1 "$count"); do
  log="$OUT/$label-$i.log"
  over="$OUT/$label-$i.over"
  rm -f "$over"
  began=$(date -u +%s)
  { swift test --skip-build > "$log.partial" 2>&1; echo "SWIFT-TEST-EXIT $?" >> "$log.partial"; mv "$log.partial" "$log"; } &
  runner=$!
  ( sleep "$cap"; [ -e "$over" ] && exit 0
    echo "WATCHDOG $label sample $i was still running after $cap s; the helper is killed"
    pkill -9 -f swiftpm-testing-helper 2>/dev/null ) &
  watchdog=$!
  wait "$runner" 2>/dev/null
  touch "$over"
  kill "$watchdog" 2>/dev/null
  wait "$watchdog" 2>/dev/null
  seconds=$(( $(date -u +%s) - began ))
  results=$(grep -c 'Test run with' "$log" || true)
  issues=$(grep -c 'recorded an issue' "$log" || true)
  exitcode=$(grep -m1 'SWIFT-TEST-EXIT' "$log" | awk '{print $2}')
  left=$(bash "$HERE/leftovers.sh" count)
  echo "AB $label sample $i: $seconds s | swift test exited ${exitcode:-none} | result lines $results | issues $issues | left behind: $left"
  if [ "$results" = 0 ]; then
    dead=$((dead + 1))
    echo "=== $label sample $i ended without a result line: its last lines ==="
    tail -n 14 "$log" | cut -c1-200
    bash "$HERE/leftovers.sh" clear
  fi
done
echo "AB-SUMMARY $label: samples $count | without a result line $dead"
