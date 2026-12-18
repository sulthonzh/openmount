#!/usr/bin/env python3
"""Summarize evidence round 6 for one job.

Evidence branch test/evidence-dnc-macos-27 only, never merged. The two real-center tests
now post again while a post goes unanswered; lines with REAL-CENTER-PROBE say which
attempt delivered. Per suite sample this prints the result of the suite, the two tests'
results with the attempt that delivered each, the losses of the loss test and the
silences of the main queue. A sample that failed also prints what distnoted logged
around the lost post. At the end come the totals of the job.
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
PLAIN = re.compile(r"\x1b\[[0-9;]*m")


def stamp(epoch):
    return time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(epoch))


def read(path):
    return [PLAIN.sub("", line) for line in open(path, errors="replace").read().splitlines()]


def distnoted_window(path, begin, end, pid):
    """Lines of the distnoted capture inside [begin, end] that name the test process or OpenMount."""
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
        if re.search(r"pid: %d\b|\[%d\]|openmount" % (pid, pid), line):
            out.append("      " + line[:250])
    header = "   distnoted lines from %s to %s: %d, of which %d name the test process or OpenMount:" % (
        stamp(begin), stamp(end), total, len(out))
    return [header] + out[:30] + (["      ... %d more" % (len(out) - 30)] if len(out) > 30 else [])


def summarize(path, distnoted):
    lines = read(path)
    print("=== %s ===" % os.path.basename(path))
    for line in lines:
        if "Test run with" in line or "recorded an issue" in line:
            print("   " + line.strip()[:260])
        if re.search(r"Test (%s|%s)\(\) (passed|failed) after" % (T1, T2), line):
            print("   " + line.strip()[:200])
    for line in lines:
        if re.match(r"\s*REAL-CENTER-PROBE", line):
            print("   " + line.strip()[:220])
    for line in lines:
        if re.match(r"\s*LOSS-PROBE", line):
            print("   " + line.strip()[:260])
    print("   main-queue silences of 3 s or more: %d | fixture cleanups: %d" % (
        sum(1 for line in lines if re.match(r"\s*STALL-PROBE", line)),
        sum(1 for line in lines if "FX-PROBE cleanup start" in line)))
    if any("recorded an issue" in line for line in lines):
        pid, epoch = None, None
        for line in lines:
            hit = re.search(r"DNC2-PROBE request posted \| epoch (\d+\.\d+)", line)
            if hit:
                epoch = float(hit.group(1))
            hit = re.search(r"DNC-PROBE ready \|.*pid (\d+)", line)
            if hit:
                pid = int(hit.group(1))
        if epoch is not None:
            print("   the start-up request of this sample was first posted at epoch %.2f (%s)" % (epoch, stamp(epoch)))
            for extra in distnoted_window(distnoted, epoch - 3, epoch + 35, pid or -1):
                print(extra)


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "/tmp"
    distnoted = os.path.join(root, "distnoted.log")
    alone = os.path.join(root, "alone.log")
    if os.path.exists(alone):
        print("=== the loss test alone, without the suite ===")
        for line in read(alone):
            if "LOSS-PROBE" in line or "Test run with" in line or "recorded an issue" in line:
                print("   " + line.strip()[:300])
    paths = sorted(glob.glob(os.path.join(root, "suite-*.log")),
                   key=lambda p: int(re.search(r"(\d+)", os.path.basename(p)).group(1)))
    if not paths:
        print("no suite logs under %s" % root)
        return 1
    for path in paths:
        try:
            summarize(path, distnoted)
        except Exception as exc:  # noqa: BLE001 - the report must not hide the other samples
            print("   could not summarize %s: %s: %s" % (os.path.basename(path), type(exc).__name__, exc))
    samples = red = again = own_list = lossy = 0
    attempts = {}
    for path in paths:
        text = "\n".join(read(path))
        samples += 1
        red += 1 if "recorded an issue" in text else 0
        again += text.count("REAL-CENTER-PROBE posting again")
        own_list += text.count("mount list within 5 s | true")
        lossy += 1 if re.search(r"LOSS-PROBE.*lost [1-9]", text) else 0
        for hit in re.finditer(r"REAL-CENTER-PROBE delivered on attempt (\d+)", text):
            attempts[hit.group(1)] = attempts.get(hit.group(1), 0) + 1
    print("TOTAL samples %d | red %d | the mount's own list arrived within 5 s in %d | posts made again %d | "
          "delivered on attempt %s | samples whose loss test lost some %d" % (
              samples, red, own_list, again, dict(sorted(attempts.items())) or "none", lossy))
    return 0


if __name__ == "__main__":
    sys.exit(main())
