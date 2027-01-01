#!/usr/bin/env python3
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
"""Holds the tag alone (dart_test.yaml) to the tests that measure time: one
that is not tagged would run beside others and go red on a busy machine.

  timed_tests.py [repository root]

A test is timed when it starts a clock (Stopwatch, DateTime.now, or the
_maxGapMs of a main isolate that must not stall) and holds something below a
bound, or when it asks for an audio output of the host, which it shares. It
carries the tag itself (tags: 'alone') or its file does (@Tags(['alone'])).
A clock outside every test, in a file that has a bound, counts for the whole
file. The time of a deadline is no measure, and neither is a clock with a
comment "Not timed: why" on its line or just above. A tag that no clock asks
for is red too: it would cost a place beside the others for nothing. The
tests of test/web have a runner of their own.
"""
import re
import sys
from pathlib import Path

CLOCK = re.compile(r'\bStopwatch\(|DateTime\.now\(|\b_maxGapMs\b')
DEADLINE = re.compile(r'[dD]eadline|isBefore|isAfter')
DEVICE = re.compile(r'\b(?:probeAudioOutput|realAudioOutputs|skipWithoutAudioDevice)\(')
BOUND = re.compile(r'\b(?:lessThan|inInclusiveRange|closeTo)')
FILE_TAG = re.compile(r"^@Tags\(\[[^\]]*'alone'", re.M)
TEST_TAG = re.compile(r"\btags: (?:\[[^\]]*)?'alone'")


def blocks(lines):
    """(first line, line past the last) of each test, as dart format lays it out."""
    for i, line in enumerate(lines):
        start = re.match(r' *(?=test(?:Widgets)?\()', line)
        if not start:
            continue
        end = re.compile(start[0] + r'[})].*;$')
        yield i, next((k for k in range(i, len(lines)) if line.endswith(');') or k > i and end.match(lines[k])),
                      len(lines) - 1) + 1


def measures(lines, i):
    if not CLOCK.search(lines[i]) or DEADLINE.search(lines[i]):
        return False
    while i > 0 and lines[i - 1].lstrip().startswith('//'):
        i -= 1
        if 'Not timed: ' in lines[i]:
            return False
    return 'Not timed: ' not in lines[i]


def problems(path, text):
    lines = text.split('\n')
    tagged = bool(FILE_TAG.search(text))
    tests, timed = set(), False
    for start, end in blocks(lines):
        tests.update(range(start, end))
        test = '\n'.join(lines[start:end])
        asks = bool(DEVICE.search(test)) or bool(BOUND.search(test)) and any(
            measures(lines, i) for i in range(start, end))
        timed |= asks
        own = bool(TEST_TAG.search(test))
        if asks and not tagged and not own:
            yield f"{path}:{start + 1}: this test measures time, and has no tag alone"
        if own and not asks:
            yield f'{path}:{start + 1}: this test is tagged alone, and measures no time'
    if any(i not in tests and measures(lines, i) for i in range(len(lines))) and BOUND.search(text):
        timed = True
        if not tagged:
            yield f'{path}: a clock outside its tests, and the file has no tag alone'
    if tagged and not timed:
        yield f'{path}: tagged alone, and measures no time'


def main(root):
    found = [p for f in sorted(root.glob('test/**/*_test.dart'))
             if f.relative_to(root).parts[1] != 'web'
             for p in problems(f.relative_to(root).as_posix(), f.read_text(encoding='utf-8'))]
    print('\n'.join(found), end='\n' if found else '')
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main(Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).parents[2])))
