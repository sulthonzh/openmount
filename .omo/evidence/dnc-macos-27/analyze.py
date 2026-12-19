#!/usr/bin/env python3
"""Summarise the samples of round 10.

Usage: analyze-v10.py <runner temp directory>

Every line of a sample log carries the epoch at which it arrived (stamp.py). Two phases
run in one job: plain (the guard of the main run loop is off, as in round 9) and kept
(the guard is armed by OM_KEEPER=on). A sample that ends through the drain leaves exit
status 0 with part of the suite unrun; in a kept sample every such moment is a KEEPER
line instead, and the sample goes on. A moment at which the guard acted is the one kind
of moment for which the tests in flight are known exactly, from the same sample: a test
was in flight from the arrival of its result minus its duration until that arrival.

Evidence of branch test/evidence-dnc-macos-27; never merges.
"""
import glob
import os
import re
import sys
from collections import Counter

LINE = re.compile(r"^(\d+\.\d+) (.*)$")
RESULT = re.compile(r"^\s*[\u2714\u2718] Test (\w+)\(\) (passed|failed) after ([\d.]+) seconds")
ISSUE = re.compile(r"recorded an issue")
RUN = re.compile(r"Test run with (\d+) tests? in (\d+) suites? (passed|failed) after ([\d.]+) seconds")
EXITED = re.compile(r"SWIFT-TEST-EXIT (\d+)")
KEEPER = re.compile(r"KEEPER the main run loop returned with no run loop under it at epoch ([\d.]+)")
PROBE = re.compile(r"EXIT-PROBE the process is leaving through exit\(\) at epoch ([\d.]+)")
THE_TWO = ("mountingPublishesThroughTheRealNotificationCenter", "theExtensionsStartUpRequestIsAnsweredWithTheMountedDrives")
SERIALIZED = "ExclusionChallengeTests"


def read_sample(path):
    sample = {"path": path, "name": os.path.basename(path), "t0": None, "tend": None, "results": [],
              "finished": None, "code": None, "keepers": [], "probe": None, "red": 0, "gaps": []}
    last = None
    for raw in open(path, errors="replace"):
        match = LINE.match(raw.rstrip("\n"))
        if not match:
            continue
        when, text = float(match.group(1)), match.group(2)
        if sample["t0"] is None:
            sample["t0"] = when
        sample["tend"] = when
        found = RESULT.match(text)
        if found:
            sample["results"].append((when, found.group(1), found.group(2), float(found.group(3))))
            if last is not None:
                sample["gaps"].append(when - last)
            last = when
            continue
        found = KEEPER.search(text)
        if found:
            sample["keepers"].append(float(found.group(1)))
            continue
        found = PROBE.search(text)
        if found:
            sample["probe"] = float(found.group(1))
            continue
        if ISSUE.search(text):
            sample["red"] += 1
            continue
        found = EXITED.search(text)
        if found:
            sample["code"] = int(found.group(1))
            continue
        found = RUN.search(text)
        if found:
            sample["finished"] = (int(found.group(1)), float(found.group(4)))
    return sample


def dead(sample):
    path = sample["path"][:-4] + ".exit.log"
    try:
        return "swift_task_asyncMainDrainQueue" in open(path, errors="replace").read()
    except OSError:
        return False


def in_flight(sample, when):
    """The tests that were running at that moment, from the results of the same sample."""
    return sorted(name for (end, name, _, duration) in sample["results"] if end - duration <= when <= end)


def show(sample):
    text = "%-10s | " % sample["name"][:-4]
    if sample["finished"]:
        text += "finished: %d tests in %.1f s, wall %.1f s" % (sample["finished"][0], sample["finished"][1], sample["tend"] - sample["t0"])
    else:
        text += "NO RESULT LINE, wall %.1f s" % (sample["tend"] - sample["t0"])
    text += " | swift test exited %s" % sample["code"]
    text += " | red lines %d" % sample["red"]
    text += " | left through the drain: %s" % ("YES" if dead(sample) else "no")
    if sample["keepers"]:
        text += " | keeper lines %d at %s" % (len(sample["keepers"]), ", ".join("+%.1f s" % (k - sample["t0"]) for k in sample["keepers"]))
    print("   " + text)


def total(phase, samples):
    print("TOTAL %s: samples %d | finished %d | without a result line %d (left through the drain %d) | red %d | with a keeper line %d | keeper lines %d" % (
        phase, len(samples), sum(1 for s in samples if s["finished"]),
        sum(1 for s in samples if not s["finished"]), sum(1 for s in samples if dead(sample=s)),
        sum(1 for s in samples if s["red"]), sum(1 for s in samples if s["keepers"]),
        sum(len(s["keepers"]) for s in samples)))


def moments(kept):
    events = []
    for sample in kept:
        for when in sample["keepers"]:
            events.append((sample, when))
    print("\n=== every moment the guard acted (%d moment(s) in %d kept sample(s)); the tests in flight come from the results of the same sample ===" % (
        len(events), sum(1 for s in kept if s["keepers"])))
    counter = Counter()
    for sample, when in events:
        names = in_flight(sample, when)
        done = sum(1 for (end, _, _, _) in sample["results"] if end <= when)
        counter.update(names)
        print("   %-10s +%6.2f s | results so far %3d | in flight %d: %s" % (
            sample["name"][:-4], when - sample["t0"], done, len(names), ", ".join(names)[:600]))
    living = [s for s in kept if s["finished"]]
    share = {}
    for sample in living:
        wall = sample["finished"][1] if sample["finished"] else sample["tend"] - sample["t0"]
        done = Counter()
        for (_, name, _, duration) in sample["results"]:
            done[name] = max(done[name], duration)
        for name, duration in done.items():
            share.setdefault(name, []).append(duration / wall if wall else 0.0)
    if events:
        print("\n   the tests most often in flight at those moments, against the share of the time they take in a living kept sample:")
        rows = sorted(counter.items(), key=lambda item: -item[1])[:16]
        for name, count in rows:
            part = sum(share.get(name, [0.0])) / len(share.get(name, [1.0]))
            print("   %3d of %d moments (%4.0f%%) | time share %5.1f%% | ratio %5.1f | %s" % (
                count, len(events), 100.0 * count / len(events), 100.0 * part, (count / len(events)) / part if part else 0.0, name))


def arrivals(samples):
    """Are the results stamped when they happen? Bursts show as gaps of a few milliseconds."""
    gaps = [g for s in samples for g in s["gaps"]]
    if not gaps:
        return
    tiny = sum(1 for g in gaps if g < 0.004)
    print("\n=== the arrival of result lines: %d gaps between two results, %d of under 4 ms (%d%%) ===" % (len(gaps), tiny, 100 * tiny / len(gaps)))


def serialized_windows(samples):
    """The tests of the serialized suite must come one after another when arrivals are true."""
    print("\n=== the serialized suite %s, in one living kept sample: arrival minus duration must not overlap the next arrival ===" % SERIALIZED)
    shown = 0
    for sample in samples:
        if not sample["finished"] or shown >= 2:
            continue
        rows = [(end - duration, end, name, duration) for (end, name, _, duration) in sample["results"]
                if name in PANEL_TESTS]
        rows.sort()
        if not rows:
            continue
        shown += 1
        print("   %s: " % sample["name"][:-4] + " | ".join("%s +%.1f to +%.1f" % (name[:28], a - sample["t0"], b - sample["t0"]) for a, b, name, _ in rows))


PANEL_TESTS = {
    "runKeyFilePanelBothResponsesThroughASwizzledModal", "runRefreshFolderPanelBothResponsesThroughASwizzledModal",
    "cacheFinderButtonTapsWithoutLaunchingFinder", "quitButtonsRunUnderACancelTerminationDelegate",
    "performCloseRunsWhenThePopoverFakesShown",
}


def the_two(samples):
    print("\n=== the two tests of the pull request ===")
    for sample in samples:
        got = {name: (status, duration) for (_, name, status, duration) in sample["results"] if name in THE_TWO}
        text = "%-10s | " % sample["name"][:-4]
        text += " | ".join("%s %s" % (label, ("%.1f s" % got[name][1]) if name in got else "no result") for label, name in zip(("T1", "T2"), THE_TWO))
        print("   " + text)


def main():
    root = sys.argv[1]
    for phase in ("plain", "kept"):
        paths = sorted((p for p in glob.glob(os.path.join(root, phase + "-*.log")) if not p.endswith(".exit.log")),
                       key=lambda p: int(re.search(r"-(\d+)\.log$", p).group(1)))
        if not paths:
            continue
        samples = []
        print("=== %s samples (%s) ===" % (phase, "the guard of the main run loop is on" if phase == "kept" else "the guard is off"))
        for path in paths:
            try:
                sample = read_sample(path)
            except Exception as error:
                print("   could not read %s: %s: %s" % (os.path.basename(path), type(error).__name__, error))
                continue
            samples.append(sample)
            show(sample)
        total(phase, samples)
        arrivals(samples)
        if phase == "kept":
            moments(samples)
            serialized_windows(samples)
        else:
            print("\n=== the plain samples that ended without a result ===")
            for sample in samples:
                if sample["finished"]:
                    continue
                when = sample["probe"]
                before = sorted((end, name) for (end, name, _, _) in sample["results"])[-4:] if sample["results"] else []
                print("   %-10s | exit() at %s | results so far %d | the last results before it: %s" % (
                    sample["name"][:-4], ("+%.1f s" % (when - sample["t0"])) if when else "?", len(sample["results"]),
                    ", ".join("%s at +%.1f" % (name[:34], end - sample["t0"]) for end, name in before)))
        the_two(samples)
        print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
