#!/bin/bash
# Runs every case of ExitRule.swift in a process of its own and prints how each ended.
# Evidence of branch test/evidence-exit-rule; never merges.
set -u
T="${RUNNER_TEMP:-/tmp}"
BIN="$T/exitrule"
CASES="cf-stop-from-main-job cf-stop-from-detached cf-stop-mode-from-detached cf-stop-while-nested cf-stop-while-nested-with-timer cf-stop-just-after-nested cf-stop-with-keeper cf-stop-twice-with-keeper nsapp-stop nsapp-terminate-cancelled nsapp-terminate-cancelled-nested about-panel popover-show-close statusbar-add-remove dnc-post-with-main-observer all-quiet runloop-spin-then-quiet all-quiet-with-main-sleep all-quiet-with-global-timer all-quiet-with-process idle main-sleep-loop detached-sleep-loop async-ticks dnc-main-observer dnc-nil-observer dnc-main-observer-removed nc-main-observer runloop-timer main-dispatch-timer main-asyncafter-long main-sleep-long nsapplication statusbar runloop-spin process-running main-read-source one-poller-ends two-pollers-one-ends menu-popup cf-stop-five-times-with-keeper cf-stop-while-nested-with-keeper cf-stop-with-keeper-installed-nested"
echo "cases: $(echo "$CASES" | wc -w | tr -d ' ') | binary: $([ -x "$BIN" ] && echo present || echo MISSING)"
survived=0
for c in $CASES; do
  log="$T/case-$c.log"
  "$BIN" "$c" > "$log" 2>&1 &
  pid=$!
  for i in $(seq 1 120); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    how="STILL RUNNING after 12 s, killed"
  else
    wait "$pid"
    how="exit $?"
  fi
  if grep -q SURVIVED "$log"; then
    survived=$((survived + 1))
  fi
  echo "CASE $c: $how | keeper lines $(grep -c 'keeper: the main run loop returned' "$log")"
  sed -E 's/^/      /' "$log" | cut -c1-240
done
echo "SUMMARY survived $survived of $(echo "$CASES" | wc -w | tr -d ' ')"
