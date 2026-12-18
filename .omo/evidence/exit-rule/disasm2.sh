#!/bin/bash
# Prints, for each slice the system libraries carry, the three functions that the
# dead samples of round 9 point at: the implementation of the drain (the callee of
# swift_task_asyncMainDrainQueue at its offset 88), the code that ends where
# swift_createDefaultExecutorsOnce begins (the return address on frame 4 of every
# dead stack), and libdispatch's main queue drain (what dispatch_main calls before
# it ends the main thread). Evidence of branch test/evidence-exit-rule; never merges.
set -u
T="${RUNNER_TEMP:-/tmp}"
export LC_ALL=C
CONC=/usr/lib/swift/libswift_Concurrency.dylib
DISP=/usr/lib/system/libdispatch.dylib
ARCHS="${ARCHS:-default arm64}"

echo "== ProductVersion $(sw_vers -productVersion) | build $(sw_vers -buildVersion)"

# first_address <file>: the address on the first instruction line of the dump.
first_address() { awk 'NR==2 { print $1; exit }' "$1"; }

for arch in $ARCHS; do
  tag="$arch"
  if [ "$arch" = default ]; then A=(); else A=(-arch "$arch"); fi
  echo "================ slice $tag ================"
  # 1. The implementation of the drain.
  xcrun otool -tV "${A[@]}" -p _swift_task_asyncMainDrainQueueImpl "$CONC" > "$T/from-impl-$tag.txt" 2> "$T/from-impl-$tag.err"
  if ! grep -q '^_swift_task_asyncMainDrainQueueImpl:' "$T/from-impl-$tag.txt"; then
    echo "[$tag] no dump of the implementation: $(head -c 200 "$T/from-impl-$tag.err" | tr '\n' ' ')"
  else
    echo "[$tag] implementation of the drain at $(first_address "$T/from-impl-$tag.txt")"
  fi
  # 2. The address of swift_createDefaultExecutorsOnce, then the exported symbol before it.
  xcrun otool -tV "${A[@]}" -p _swift_createDefaultExecutorsOnce "$CONC" > "$T/from-create-$tag.txt" 2> "$T/from-create-$tag.err"
  if ! grep -q '^_swift_createDefaultExecutorsOnce:' "$T/from-create-$tag.txt"; then
    echo "[$tag] no dump of swift_createDefaultExecutorsOnce: $(head -c 200 "$T/from-create-$tag.err" | tr '\n' ' ')"
    continue
  fi
  create=$(first_address "$T/from-create-$tag.txt")
  create=${create#0x}
  echo "[$tag] swift_createDefaultExecutorsOnce at $create"
  prev=$(xcrun nm "${A[@]}" -n "$CONC" 2>/dev/null | python3 -c "
import sys
create = int(sys.argv[1], 16)
best = None
for line in sys.stdin:
    parts = line.split()
    if len(parts) >= 3 and parts[1] in 'TtSsDd':
        try:
            a = int(parts[0], 16)
        except ValueError:
            continue
        if a < create:
            best = (a, parts[2])
print('%x %s' % best if best else '')
" "$create")
  if [ -n "$prev" ]; then
    prevaddr=${prev%% *}; prevsym=${prev#* }
    echo "[$tag] exported symbol before it: $prevsym at 0x$prevaddr ($(( 0x$create - 0x$prevaddr )) bytes)"
    xcrun otool -tV "${A[@]}" -p "$prevsym" "$CONC" > "$T/from-prev-$tag.txt" 2> "$T/from-prev-$tag.err"
  else
    echo "[$tag] nm gave nothing that could be used; the whole text is dumped instead"
    xcrun otool -tV "${A[@]}" "$CONC" > "$T/from-prev-$tag.txt" 2> "$T/from-prev-$tag.err"
  fi
  python3 - "$T" "$tag" "$create" <<'PY'
import re, sys
T, tag, create = sys.argv[1], sys.argv[2], int(sys.argv[3], 16)
ADDR = re.compile(r"^([0-9a-f]{9,16})\s")
LABEL = re.compile(r"^([A-Za-z_][\w.$]*):$")
lines = open("%s/from-prev-%s.txt" % (T, tag), errors="replace").read().splitlines()
labels, pending = [], None
for i, line in enumerate(lines):
    m = LABEL.match(line)
    if m:
        pending = m.group(1)
        continue
    a = ADDR.match(line)
    if a and pending:
        labels.append((int(a.group(1), 16), pending))
        pending = None
before = [b for b in labels if b[0] < create]
print("[%s] labelled functions in the dump: %d | the one before swift_createDefaultExecutorsOnce: %s at 0x%x, %d bytes before" % (
    tag, len(labels), before[-1][1] if before else "?", before[-1][0] if before else 0,
    create - before[-1][0] if before else -1))
lo = before[-1][0] if before else create - 0x400
block = [l for l in lines if ADDR.match(l) and lo <= int(ADDR.match(l).group(1), 16) <= create]
open("%s/before-create-%s.txt" % (T, tag), "w").write("\n".join(block) + "\n")
print("[%s] code from that label to the first byte of swift_createDefaultExecutorsOnce: %d lines" % (tag, len(block)))
# the implementation: up to the next label
try:
    ilines = open("%s/from-impl-%s.txt" % (T, tag), errors="replace").read().splitlines()
    impl, end, count = None, None, 0
    for i, line in enumerate(ilines):
        m = LABEL.match(line)
        if m:
            name = m.group(1)
            if name == "_swift_task_asyncMainDrainQueueImpl":
                a = ADDR.match(ilines[i + 1])
                impl = int(a.group(1), 16)
                count = 0
            elif impl is not None and end is None:
                a = ADDR.match(ilines[i + 1])
                end = int(a.group(1), 16)
                break
        elif impl is not None:
            count += 1
    block = [l for l in ilines if ADDR.match(l) and impl <= int(ADDR.match(l).group(1), 16) < end]
    open("%s/impl-%s.txt" % (T, tag), "w").write("\n".join(block) + "\n")
    print("[%s] the implementation of the drain: 0x%x to 0x%x (%d bytes), %d lines" % (tag, impl, end, end - impl, len(block)))
except Exception as e:
    print("[%s] implementation not read: %s" % (tag, e))
PY
  echo "---- [$tag] the code that ends where swift_createDefaultExecutorsOnce begins: last 90 lines ----"
  tail -n 90 "$T/before-create-$tag.txt" | cut -c1-180
  echo "---- [$tag] the implementation of the drain: first 170 lines ----"
  cut -c1-180 "$T/impl-$tag.txt" | head -n 170
done

echo "================ libdispatch ================"
xcrun otool -tV "$DISP" > "$T/dispatch-all.txt" 2> "$T/dispatch-all.err"
if grep -q '^__dispatch_main_queue_drain:' "$T/dispatch-all.txt"; then
  awk '/^__dispatch_main_queue_drain:/ { p = 1 } p { print; n++ } n > 400 { exit }' "$T/dispatch-all.txt" > "$T/drain.txt"
  python3 - "$T/drain.txt" <<'PY'
import re, sys
ADDR = re.compile(r"^([0-9a-f]{9,16})\s")
LABEL = re.compile(r"^([A-Za-z_][\w.$]*):$")
lines = open(sys.argv[1], errors="replace").read().splitlines()
start = int(ADDR.match(lines[1]).group(1), 16)
end, n = None, 0
for line in lines[2:]:
    if LABEL.match(line):
        break
    n += 1
block = lines[:n + 2]
open(sys.argv[1], "w").write("\n".join(block) + "\n")
print("__dispatch_main_queue_drain: %d instructions" % n)
PY
  echo "---- libdispatch: __dispatch_main_queue_drain, first 200 lines ----"
  cut -c1-180 "$T/drain.txt" | head -n 200
else
  echo "no label __dispatch_main_queue_drain in the dump: $(head -c 200 "$T/dispatch-all.err" | tr '\n' ' ')"
  grep -n 'dispatch_main_queue_drain' "$T/dispatch-all.txt" | head -n 5
fi
