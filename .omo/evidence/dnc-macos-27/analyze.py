#!/usr/bin/env python3
"""Summarize the probes of evidence round 5 for one job.

Evidence branch test/evidence-dnc-macos-27 only, never merged. Reads the logs of the
job and prints, per sample: the result of the suite, the two instrumented tests' own
lines, the loss test's lines, every silence of the main queue, the fixture cleanups
that took long, and, for a sample that failed, what distnoted logged around the lost
notification.
"""
import bisect
import calendar
import glob
import os
import re
import sys
import time

T1 = "mountingPublishesThroughTheRealNotificationCenter"
T2 = "theExtensionsStartUpRequestIsAnsweredWithTheMountedDrives"


def stamp(epoch):
    return time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(epoch))


def distnoted_window(path, begin, end, pid):
    """Lines of the distnoted capture inside [begin, end] that name the test process or OpenMount.

    The capture's timestamps are the runner's local time, which is UTC on these runners.
    """
    if not os.path.exists(path):
        return ["   (no distnoted capture in this job)"]
    lines = open(path, errors="replace").read().splitlines()
    moments = []
    for line in lines:
        hit = re.match(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)", line)
        moments.append(calendar.timegm(time.strptime(hit.group(1), "%Y-%m-%d %H:%M:%S")) if hit else -1)
    first = bisect.bisect_left(moments, begin - 1)
    out, total = [], 0
    for line, moment in zip(lines[first:], moments[first:]):
        if moment < 0:
            continue
        if moment > end:
            break
        if moment < begin:
            continue
        total += 1
        if re.search(r"pid: %d\b|\[%d\]|\(%d\)|openmount" % (pid, pid, pid), line):
            out.append("      " + line[:250])
    header = "   distnoted lines from %s to %s: %d, of which %d name the test process or OpenMount:" % (
        stamp(begin), stamp(end), total, len(out))
    return [header] + out[:30] + (["      ... %d more" % (len(out) - 30)] if len(out) > 30 else [])


def summarize(path, distnoted):
    text = open(path, errors="replace").read()
    lines = re.sub(r"\x1b\[[0-9;]*m", "", text).splitlines()
    print("=== %s ===" % os.path.basename(path))
    for line in lines:
        if "Test run with" in line:
            print("   " + line.strip()[:170])
    for line in lines:
        if "recorded an issue" in line or re.search(
                r"Test (%s|%s|probeDistributedNotificationLoss)\(\) (passed|failed) after" % (T1, T2), line):
            print("   " + line.strip()[:230])
    for line in lines:
        if re.match(r"\s*(DNC-?2?-PROBE|LOSS-PROBE|STALL-PROBE)", line):
            print("   " + line.strip()[:700])
    cleanups = {}
    for line in lines:
        hit = re.search(r"FX-PROBE cleanup start \| root (\S+) \| epoch (\d+\.\d+) \| main thread (\S+)", line)
        if hit:
            cleanups[hit.group(1)] = [float(hit.group(2)), None, hit.group(3)]
        hit = re.search(r"FX-PROBE cleanup end \| root (\S+) \| after (\d+(?:\.\d+)?) s", line)
        if hit and hit.group(1) in cleanups:
            cleanups[hit.group(1)][1] = cleanups[hit.group(1)][0] + float(hit.group(2))
    long_ones = sorted(
        [(round(c[1] - c[0], 1), c[2]) for c in cleanups.values() if c[1] is not None and c[1] - c[0] >= 2], reverse=True)
    print("   fixture cleanups %d | longer than 2 s (seconds, on main thread): %s" % (len(cleanups), long_ones[:6] or "none"))
    pid = None
    for line in lines:
        hit = re.search(r"DNC-PROBE ready \|.*pid (\d+)", line)
        if hit:
            pid = int(hit.group(1))
    lost = []
    for line in lines:
        if "DNC2-PROBE wait ended | answered false" in line:
            lost.append(("the request of the start-up test", "DNC2-PROBE request posted"))
        if "DNC-PROBE wait ended | nil-queue observer arrived false" in line:
            lost.append(("the folder list of the mount test", "DNC-PROBE mount returned"))
    for what, marker in lost:
        epoch = None
        for line in lines:
            if marker in line:
                hit = re.search(r"epoch (\d+\.\d+)", line)
                if hit:
                    epoch = float(hit.group(1))
        if epoch is None:
            print("   LOST %s: the time of its post was not found" % what)
            continue
        print("   LOST %s: posted at epoch %.2f (%s), never arrived" % (what, epoch, stamp(epoch)))
        for extra in distnoted_window(distnoted, epoch - 3, epoch + 35, pid or -1):
            print(extra)


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "/tmp"
    distnoted = os.path.join(root, "distnoted.log")
    alone = os.path.join(root, "alone.log")
    if os.path.exists(alone):
        print("=== the loss test alone, without the suite ===")
        for line in re.sub(r"\x1b\[[0-9;]*m", "", open(alone, errors="replace").read()).splitlines():
            if "LOSS-PROBE" in line or "Test run with" in line or "recorded an issue" in line:
                print("   " + line.strip()[:400])
    paths = glob.glob(os.path.join(root, "suite-*.log"))
    paths.sort(key=lambda p: int(re.search(r"(\d+)", os.path.basename(p)).group(1)))
    if not paths:
        print("no suite logs under %s" % root)
        return 1
    for path in paths:
        try:
            summarize(path, distnoted)
        except Exception as exc:  # noqa: BLE001 - the report must not hide the other samples
            print("   could not summarize %s: %s: %s" % (os.path.basename(path), type(exc).__name__, exc))
    return 0


if __name__ == "__main__":
    sys.exit(main())
