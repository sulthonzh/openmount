#!/bin/bash
# Runs the canonical gate of the repository, scripts/test.sh, N times in each of two phases,
# and prints what every run and every group did.
#   gate.sh <plain runs> <kept runs>
# plain: the gate exactly as CI runs it after the tests are built. kept: with OM_KEEPER=on in
# the environment, so that the guard of the main run loop is armed in the first fixture of
# every group's process. The guard runs the main run loop again when it returns with no run
# loop under it, and writes KEEPER.
# scripts/test.sh runs three groups in three processes (views, appkit, core) and stops at the
# first group that fails. A process that ended through the drain prints no result line, and
# the script fails that group ("exited cleanly (code 0) before Swift Testing completed"), so
# one dead process makes the gate red. For every run this prints the exit code of the script,
# its duration, its FAIL lines, the keeper lines, and for every group that ran: its result
# line and how many processes of the group left through the drain (the exit probe names the
# drain in the stack of such a process). The log of every group is kept per run.
# After every run what the processes left behind is counted, and removed when a process ended
# through the drain (leftovers.sh).
# Evidence of branch test/evidence-dnc-macos-27; never merges.
set -u
plain="${1:?how many plain runs}"
kept="${2:?how many kept runs}"
T="${RUNNER_TEMP:-/tmp}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
OUT="$T/gate"
mkdir -p "$OUT"
cd "$ROOT"
export NSUNBUFFEREDIO=YES
plain_runs=0
plain_red=0
plain_drained=0
kept_runs=0
kept_red=0
kept_drained=0

for phase in plain kept; do
  if [ "$phase" = plain ]; then number="$plain"; else number="$kept"; fi
  for i in $(seq 1 "$number"); do
    rm -f build/tests/test-views.log build/tests/test-appkit.log build/tests/test-core.log
    exitlog="$OUT/$phase-$i.exit.log"
    rm -f "$exitlog"
    unset OM_KEEPER
    if [ "$phase" = kept ]; then export OM_KEEPER=on; fi
    began=$(date -u +%s)
    echo "=== $phase run $i starts at $(date -u +%H:%M:%SZ) ==="
    OM_EXIT_PROBE_LOG="$exitlog" bash scripts/test.sh > "$OUT/$phase-$i.log" 2>&1
    code=$?
    unset OM_KEEPER
    groups=""
    drained=0
    for g in views appkit core; do
      src="build/tests/test-$g.log"
      if [ ! -f "$src" ]; then groups="$groups | $g did not run"; continue; fi
      cp "$src" "$OUT/$phase-$i-$g.log"
      results=$(grep -c 'Test run with' "$src" || true)
      probes=$(grep -c 'EXIT-PROBE the process is leaving' "$src" || true)
      drains=$(grep -c -E 'swift_task_asyncMainDrainQueue \+ [0-9]+ *$' "$src" || true)
      drained=$((drained + drains))
      result=$(grep 'Test run with' "$src" | tail -n 1 | sed -E 's/^[[:space:]]+//' | cut -c1-72)
      groups="$groups | $g: ${result:-NO RESULT LINE} (result lines $results, exits through the drain $drains, probes $probes)"
    done
    keepers=$(grep -c 'KEEPER the main run loop returned' "$OUT/$phase-$i.log" || true)
    if [ "$phase" = plain ]; then
      plain_runs=$((plain_runs + 1))
      plain_drained=$((plain_drained + drained))
      if [ "$code" != 0 ]; then plain_red=$((plain_red + 1)); fi
    else
      kept_runs=$((kept_runs + 1))
      kept_drained=$((kept_drained + drained))
      if [ "$code" != 0 ]; then kept_red=$((kept_red + 1)); fi
    fi
    left=$(bash "$HERE/leftovers.sh" count)
    echo "GATE $phase run $i: $(( $(date -u +%s) - began )) s | scripts/test.sh exited $code | keeper lines $keepers | left behind: processes ${left% *} roots ${left#* }$groups"
    grep -E 'test.sh: FAIL' "$OUT/$phase-$i.log" | cut -c1-200 || true
    if [ "$drained" != 0 ] || [ "${left% *}" != 0 ] || [ "${left#* }" != 0 ]; then
      bash "$HERE/leftovers.sh" clear
    fi
    echo "=== $phase run $i ends at $(date -u +%H:%M:%SZ) ==="
  done
done
echo "GATE-SUMMARY plain: runs $plain_runs | red $plain_red | processes that left through the drain $plain_drained"
echo "GATE-SUMMARY kept: runs $kept_runs | red $kept_red | processes that left through the drain $kept_drained"
