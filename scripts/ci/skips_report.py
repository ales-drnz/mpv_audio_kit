#!/usr/bin/env python3
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
"""Judges the tests a job skipped, by test/expected_skips.tsv, and leaves
skips-<part>.json for the release gate of libmpv-scripts.

  skips_report.py <platform> <part> <json report of flutter test>...

A test that never ended is red, and so is a report without an end. A skip
that no row names is red, and so is a row that names a test which ran
here. A row with * covers all that its file skips, and the file of the gate
says how many. A row whose reason starts with "sometimes:" names a test that
the host decides, and is right either way. A test that one report of the job
skips and another one runs is no skip. The environment is the one of case_report.py.
"""
import json
import re
import sys
from collections import Counter
from pathlib import Path

from case_report import rows, under_test


def tests(report, red):
    """(file under test/, name, skipped) for each test of a json report. What
    the run cut short goes to red."""
    paths, names, open_ = {}, {}, {}
    ended = False
    for line in Path(report).read_text(encoding='utf-8', errors='replace').splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        kind = event.get('type') if isinstance(event, dict) else None
        if kind == 'suite':
            path = (event['suite']['path'] or '').replace('\\', '/')
            paths[event['suite']['id']] = re.sub(r'^.*?(?:^|/)test/', '', path)
        elif kind == 'testStart':
            test = event['test']['id']
            names[test] = open_[test] = (paths.get(event['test']['suiteID'], ''), event['test']['name'])
        elif kind == 'testDone':
            open_.pop(event['testID'], None)
            if not event['hidden']:
                yield *names[event['testID']], event['skipped']
        elif kind == 'done':
            ended = True
    red += [f'{file} started "{name}", which never ended' for file, name in open_.values()]
    if not ended:
        red.append(f'{report} has no end: the run stopped short')


def main(platform, part, reports):
    if platform not in [row[0] for row in rows('case_platforms.tsv', 3)]:
        sys.exit(f'::error::{platform} is not in test/case_platforms.tsv')
    missing = [r for r in reports if not Path(r).is_file()]
    red = [f'there is no report {r}' for r in missing]
    seen = [t for r in reports if r not in missing for t in tests(r, red)]
    ran = {(file, name) for file, name, skipped in seen if not skipped}
    skipped = {(file, name) for file, name, skip in seen if skip} - ran
    listed = {(file, name): why for p, file, name, why in rows('expected_skips.tsv', 4)
              if p == platform and '.' in file}

    counts = Counter()
    for file, name in sorted(skipped):
        row = next((r for r in ((file, name), (file, '*')) if r in listed), None)
        if row:
            counts[row] += 1
        else:
            red.append(f'{file} skipped "{name}", and no row of test/expected_skips.tsv says so')
    red += [f'{file} ran "{name}", and test/expected_skips.tsv says it is skipped'
            for file, name in sorted(listed.keys() & ran)
            if not listed[file, name].startswith('sometimes:')]
    Path(f'skips-{part}.json').write_text(json.dumps({
        'format': 1, 'platform': platform, 'part': part,
        **{k: v for k, v in under_test().items() if k != 'libmpv'},
        'skips': [{'file': f, 'test': n, 'count': c} for (f, n), c in sorted(counts.items())],
    }, indent=1) + '\n', encoding='utf-8')
    print(f'{part} on {platform}: {len(ran)} tests ran, {len(skipped)} skipped')
    for line in red:
        print(f'::error title=Skips on {platform}::{line}')
    return 1 if red else 0


if __name__ == '__main__':
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    sys.stdout.reconfigure(encoding='utf-8')
    sys.exit(main(*sys.argv[1:3], sys.argv[3:]))
