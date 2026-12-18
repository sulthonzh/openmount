#!/usr/bin/env python3
"""Summarize the probes of evidence round 4 for one job.

Evidence branch test/evidence-dnc-macos-27 only, never merged. Reads the
suite logs of the job and prints, per sample: the result of the suite, the
two instrumented tests' own lines, every stall of the main queue with the
main thread's frames, and the fixture cleanups that ran inside a stall.
"""
import glob
import os
import re
import sys

T1 = "mountingPublishesThroughTheRealNotificationCenter"
T2 = "theExtensionsStartUpRequestIsAnsweredWithTheMountedDrives"


def summarize(path):
    text = open(path, errors="replace").read()
    lines = re.sub(r"\x1b\[[0-9;]*m", "", text).splitlines()
    print("=== %s ===" % os.path.basename(path))
    for line in lines:
        if "Test run with" in line:
            print("   " + line.strip()[:170])
    for line in lines:
        if "recorded an issue" in line or re.search(r"Test (%s|%s)\(\) (passed|failed) after" % (T1, T2), line):
            print("   " + line.strip()[:230])
    for line in lines:
        if re.match(r"\s*DNC-?2?-PROBE", line):
            print("   " + line.strip()[:950])
    stalls = []
    for line in lines:
        hit = re.search(r"STALL-PROBE the main queue has been silent for (\d+) s at epoch (\d+)", line)
        if hit:
            stalls.append({"silent": int(hit.group(1)), "epoch": int(hit.group(2)), "frames": []})
            continue
        if "STALL-PROBE" in line and "the main queue has been silent" not in line and " frame " not in line:
            print("   " + line.strip()[:230])
        if "STALL-PROBE frame" in line and stalls and len(stalls[-1]["frames"]) < 16:
            stalls[-1]["frames"].append(line.split("STALL-PROBE frame", 1)[1].strip()[:175])
    cleanups = {}
    for line in lines:
        hit = re.search(r"FX-PROBE cleanup start \| root (\S+) \| epoch (\d+\.\d+) \| main thread (\S+)", line)
        if hit:
            cleanups[hit.group(1)] = [float(hit.group(2)), None, hit.group(3)]
        hit = re.search(r"FX-PROBE cleanup end \| root (\S+) \| after (\d+(?:\.\d+)?) s", line)
        if hit and hit.group(1) in cleanups:
            cleanups[hit.group(1)][1] = cleanups[hit.group(1)][0] + float(hit.group(2))
    long_ones = sorted(
        [(round(c[1] - c[0], 1), c[2]) for c in cleanups.values() if c[1] is not None and c[1] - c[0] >= 2],
        reverse=True,
    )
    print("   fixture cleanups %d | longer than 2 s (seconds, on main thread): %s" % (len(cleanups), long_ones[:10] or "none"))
    for stall in stalls:
        begin, end = stall["epoch"] - stall["silent"] - 1.0, stall["epoch"] + 1.0
        inside = []
        for root, c in cleanups.items():
            if c[0] <= end and (c[1] is None or c[1] >= begin):
                inside.append((root[-12:], round(c[0], 1), None if c[1] is None else round(c[1], 1), c[2]))
        print("   STALL silent %d s by epoch %d | fixture cleanups running inside it (root, start, end, main): %s"
              % (stall["silent"], stall["epoch"], inside[:6] or "none"))
        for frame in stall["frames"]:
            print("      " + frame)
    if not stalls:
        print("   no stall of the main queue (3 s or longer) in this sample")


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "/tmp"
    paths = glob.glob(os.path.join(root, "suite-*.log"))
    paths.sort(key=lambda p: int(re.search(r"(\d+)", os.path.basename(p)).group(1)))
    if not paths:
        print("no suite logs under %s" % root)
        return 1
    for path in paths:
        try:
            summarize(path)
        except Exception as exc:  # noqa: BLE001 - the report must not hide the other samples
            print("   could not summarize %s: %s: %s" % (os.path.basename(path), type(exc).__name__, exc))
    return 0


if __name__ == "__main__":
    sys.exit(main())
