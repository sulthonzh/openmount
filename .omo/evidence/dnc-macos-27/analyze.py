#!/usr/bin/env python3
"""Summarize evidence round 7 for one job.

Evidence branch test/evidence-dnc-macos-27 only, never merged. The two real-center tests
are the ones the pull request carries: while the list goes unanswered, the drive is
mounted again (T1) or the start-up request is posted again (T2), four attempts at most,
five seconds apart. The duration of each test holds one mount, which took 6 to 18 s on
macOS 27 in round 5, so a duration does not say whether a later attempt delivered; they
are printed and not read further. Per suite sample this prints the result, the durations
of the two tests, the losses of the loss test and the silences of the main queue; a
sample that failed or printed no result also prints the lines that say why. The loss
test is the control: a sample whose loss test lost posts ran while the system was
dropping notifications. At the end come the totals.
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


def summarize(path):
    lines = read(path)
    result = result_of(lines)
    red = any("recorded an issue" in line for line in lines)
    print("=== %s ===" % os.path.basename(path))
    print("   %s" % (result[:200] if result else "NO RESULT LINE"))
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
    if red or not result:
        for line in [line.strip() for line in lines if "recorded an issue" in line][:25]:
            print("   " + line[:220])
    if not result:
        print("   the last 40 lines of the sample:")
        for line in lines[-40:]:
            print("      " + line[:200])
    return red or not result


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
            bad += 1 if summarize(path) else 0
        except Exception as exc:  # noqa: BLE001 - the report must not hide the other samples
            print("   could not summarize %s: %s: %s" % (os.path.basename(path), type(exc).__name__, exc))
            bad += 1
    samples = red = missing = lossy = 0
    seen = {T1: [], T2: []}
    for path in paths:
        lines = read(path)
        got = durations(lines)
        samples += 1
        red += 1 if any("recorded an issue" in line for line in lines) else 0
        missing += 1 if result_of(lines) is None else 0
        lossy += 1 if any(re.search(r"LOSS-PROBE.*lost [1-9]", line) for line in lines) else 0
        for label in seen:
            if label in got:
                seen[label].append(got[label][1])
    print("TOTAL samples %d | red %d | without a result line %d | bad by either %d | "
          "samples whose loss test lost some %d" % (samples, red, missing, bad, lossy))
    for label, short in ((T1, "T1"), (T2, "T2")):
        values = sorted(seen[label])
        if values:
            print("%s durations in seconds, sorted, %d samples: %s | median %.1f s" % (
                short, len(values), " ".join("%.1f" % v for v in values), values[len(values) // 2]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
