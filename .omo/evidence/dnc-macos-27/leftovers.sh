#!/bin/bash
# What a sample of the suite left behind on the runner: fixture processes (their command
# lines name a path under a fixture root, om-tests-<uuid>) and fixture roots. A sample that
# ends through the drain never runs its cleanups, and what it leaves makes the samples after
# it slower (round 9: about 58 processes and about 103 roots after the first death).
#   leftovers.sh count   prints "<processes> <roots>"
#   leftovers.sh clear   removes both and prints the counts before and after
# Evidence of branch test/evidence-dnc-macos-27; never merges.
set -u
PATTERN='/om-tests-[0-9A-Fa-f-]{36}/'

count() {
  local processes roots
  processes=$(pgrep -f "$PATTERN" 2>/dev/null | wc -l | tr -d ' ')
  roots=$(ls -d "${TMPDIR:-/tmp/}"om-tests-* 2>/dev/null | wc -l | tr -d ' ')
  echo "$processes $roots"
}

clear() {
  local before p
  before=$(count)
  for p in $(pgrep -f "$PATTERN" 2>/dev/null); do
    kill -9 "$p" 2>/dev/null || true
  done
  rm -rf "${TMPDIR:-/tmp/}"om-tests-* 2>/dev/null || true
  sleep 0.2
  echo "removed what the sample left behind: processes and roots before ${before}, after $(count)"
}

case "${1:-count}" in
  count) count ;;
  clear) clear ;;
  *) echo "usage: leftovers.sh count|clear" >&2; exit 2 ;;
esac
