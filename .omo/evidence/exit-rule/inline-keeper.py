#!/usr/bin/env python3
"""Put the guard of the main run loop into the matrix program, from the one text both sides
share (keeper-body.swift.txt; the suite's fixtures take it through add-trace-and-keeper.py).

Usage: inline-keeper.py <keeper-body.swift.txt> <ExitRule.swift.txt>

Replaces what stands between the lines // KEEPER-BEGIN and // KEEPER-END (both are kept).
Idempotent. Evidence of branch test/evidence-exit-rule; never merges.
"""
import sys

WRAPPERS = """    static func install() {
        watch(depth: 1)
    }

    private static func keeperNote(_ text: String) {
        note("keeper: " + text)
    }

    private static func traceNote(_ text: String) {
        note("keeper-trace " + text)
    }
"""


def main():
    body = open(sys.argv[1]).read().rstrip("\n")
    assert body.count("    // WRAPPERS\n") == 1, body.count("    // WRAPPERS\n")
    text = body.replace("    // WRAPPERS\n", WRAPPERS)
    path = sys.argv[2]
    source = open(path).read()
    begin, end = "// KEEPER-BEGIN\n", "// KEEPER-END\n"
    assert source.count(begin) == 1 and source.count(end) == 1, (source.count(begin), source.count(end))
    start = source.index(begin) + len(begin)
    stop = source.index(end)
    assert start <= stop
    open(path, "w").write(source[:start] + text + "\n" + source[stop:])
    print("%s: the guard is the shared text, %d lines between the marks" % (
        path.rsplit("/", 1)[-1], text.count("\n") + 1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
