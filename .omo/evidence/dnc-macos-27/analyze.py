#!/usr/bin/env python3
"""Summarize evidence round 9 for one job.

Evidence branch test/evidence-dnc-macos-27 only, never merged. Round 9 runs two variants
of the suite in a loop: pr, the tests of the pull request (three attempts, ten seconds
apart), and main, the test file of round 5 (a9ce1b9), where the two real-center tests
wait once for thirty seconds. It records how each sample ended. Per sample this prints
the state, the exit status of swift test, whether the exit probe fired (the process left
through exit()) and with how many frames, the durations of the two tests, the losses of
the loss test and the silences of the main queue. For a sample without a result it prints
the first frames of the exiting thread's stack and the lines that say why. At the end come
the totals: samples without a result are split into those that left through exit() and
those that did not (killed by a signal, or crashed).
"""
import glob
import os
import re
import sys

T1 = "mountingPublishesThroughTheRealNotificationCenter"
T2 = "theExtensionsStartUpRequestIsAnsweredWithTheMountedDrives"
PLAIN = re.compile(r"\x1b\[[0-9;]*m")
DURATION = re.compile(r"Test (%s|%s)\(\) (passed|failed) after ([\d.]+) seconds" % (T1, T2))
LOST = re.compile(r"LOSS-PROBE.*\| ([^|]+) \| \d+ posts.*lost (\d+)")
CODE = re.compile(r"EXIT-CODE sample (\d+): swift test exited (-?\d+)")
FIRST, LAST = "EXIT-PROBE the process is leaving", "EXIT-PROBE end"


def read(path):
    return [PLAIN.sub("", line) for line in open(path, errors="replace").read().splitlines()]


def durations(lines):
    out = {}
    for line in lines:
        hit = DURATION.search(line)
        if hit:
            out[hit.group(1)] = (hit.group(2), float(hit.group(3)))
    return out


def result_of(lines):
    return next((line.strip() for line in lines if "Test run with" in line), None)


def code_of(lines):
    hit = next((CODE.search(line) for line in lines if CODE.search(line)), None)
    return int(hit.group(2)) if hit else None


def stack_of(lines, path):
    """The frames of the exit probe, from the sample log or from its exit file."""
    frames, inside = [], False
    for source in (lines, read(path.replace("suite-", "exit-")) if os.path.exists(path.replace("suite-", "exit-")) else []):
        for line in source:
            if FIRST in line:
                inside, frames = True, []
            elif LAST in line:
                inside = False
            elif inside and line.strip():
                frames.append(line.rstrip())
        if frames:
            return frames
    return frames


def summarize(path):
    lines = read(path)
    result, code, frames = result_of(lines), code_of(lines), stack_of(lines, path)
    red = any("recorded an issue" in line for line in lines)
    state = "green" if result and not red else ("red" if result else "NO RESULT")
    print("=== %s ===" % os.path.basename(path))
    print("   %s | swift test exited %s | exit probe: %s" % (
        state, code, "%d frames" % len(frames) if frames else "none"))
    if result:
        print("   %s" % result[:200])
    got = durations(lines)
    for label, short in ((T1, "T1"), (T2, "T2")):
        if label in got:
            print("   %s %s after %.2f s" % (short, got[label][0], got[label][1]))
        else:
            print("   %s printed no result" % short)
    lost = ["%s: %s" % (hit.group(1).strip(), hit.group(2)) for hit in (LOST.search(line) for line in lines) if hit]
    if lost:
        print("   loss test lost " + "; ".join(lost))
    print("   main-queue silences of 3 s or more: %d" % sum(1 for line in lines if re.match(r"\s*STALL-PROBE", line)))
    if red:
        for line in [line.strip() for line in lines if "recorded an issue" in line][:25]:
            print("   " + line[:220])
    if not result:
        if frames:
            print("   the process left through exit(); the exiting thread, innermost frame first:")
            for line in frames[:30]:
                print("      " + re.sub(r"\s+", " ", line.strip())[:230])
        else:
            print("   no exit probe line: the process was killed by a signal or crashed; its last lines:")
            for line in lines[-12:]:
                print("      " + line[:200])
    return red or not result, frames


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "/tmp"
    alone = os.path.join(root, "alone.log")
    if os.path.exists(alone):
        print("=== the loss test alone, without the suite ===")
        for line in read(alone):
            if "LOSS-PROBE" in line or "Test run with" in line:
                print("   " + re.sub(r"\s+", " ", line.strip())[:260])
    paths = sorted(glob.glob(os.path.join(root, "suite-*.log")),
                   key=lambda p: int(re.search(r"(\d+)", os.path.basename(p)).group(1)))
    if not paths:
        print("no suite logs under %s" % root)
        return 1
    bad = 0
    for path in paths:
        try:
            failed, _ = summarize(path)
            bad += 1 if failed else 0
        except Exception as exc:  # noqa: BLE001 - the report must not hide the other samples
            print("   could not summarize %s: %s: %s" % (os.path.basename(path), type(exc).__name__, exc))
            bad += 1
    samples = red = missing = through_exit = lossy = 0
    codes, seen = {}, {T1: [], T2: []}
    for path in paths:
        lines = read(path)
        got, code, frames = durations(lines), code_of(lines), stack_of(lines, path)
        samples += 1
        red += 1 if any("recorded an issue" in line for line in lines) else 0
        if result_of(lines) is None:
            missing += 1
            through_exit += 1 if frames else 0
        lossy += 1 if any(re.search(r"LOSS-PROBE.*lost [1-9]", line) for line in lines) else 0
        codes[code] = codes.get(code, 0) + 1
        for label in seen:
            if label in got:
                seen[label].append(got[label][1])
    print("TOTAL samples %d | red %d | without a result line %d | of those, left through exit() %d, killed or crashed %d | "
          "bad by either %d | samples whose loss test lost some %d" % (samples, red, missing, through_exit, missing - through_exit, bad, lossy))
    print("exit statuses of swift test: " + ", ".join("%s x%d" % (k, v) for k, v in sorted(codes.items(), key=lambda kv: (kv[0] is None, kv[0]))))
    for label, short in ((T1, "T1"), (T2, "T2")):
        values = sorted(seen[label])
        if values:
            print("%s durations in seconds, sorted, %d samples: %s | median %.1f s" % (
                short, len(values), " ".join("%.1f" % v for v in values), values[len(values) // 2]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
