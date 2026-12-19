#!/usr/bin/env python3
"""Prefix every line of standard input with the epoch at which it arrived.

Usage: <command> | python3 -u stamp.py > <log>

Evidence of branch test/evidence-dnc-macos-27; never merges. Every line is written out
at once, so the epoch is the moment the line reached this filter, not the moment the
file was flushed. With it the results of the tests, the lines of the probes and the
exit of the process stand on one time axis per sample.
"""
import sys
import time


def main():
    output = sys.stdout.buffer
    for line in iter(sys.stdin.buffer.readline, b""):
        output.write(b"%.3f " % time.time() + line)
        output.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main())
