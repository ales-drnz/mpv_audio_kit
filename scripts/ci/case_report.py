#!/usr/bin/env python3
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
"""Makes cases-<platform>.json, which the release gate of libmpv-scripts
reads, of what the cases said (test_app/integration_test/_helpers/cases), and
judges it: a case that failed, one that never ended, a skip that
test/expected_skips.tsv does not list and a listed one that ran are red.

  case_report.py <platform> <log>...

Of several logs the last one with an announcement counts: the tries of a
file, or two captures of one run. The file is written in the current
directory, also when the app died half way. MAK_LIBMPV_RELEASE is the release
under test (the pin without it), MAK_BUILD the libmpv-scripts run it came
from, and MAK_KIT the commit (HEAD without it).
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def rows(name, columns):
    """The rows of test/<name>, a table with tabs."""
    out = []
    for number, line in enumerate((ROOT / 'test' / name).read_text(encoding='utf-8').splitlines(), 1):
        if not line.strip() or line.startswith('#'):
            continue
        cells = line.split('\t')
        if len(cells) != columns or not all(c.strip() for c in cells):
            sys.exit(f'::error::test/{name}:{number} has not {columns} columns with one tab between them')
        out.append(cells)
    return out


def under_test():
    """What every file says of the run."""
    kit = os.environ.get('MAK_KIT') or subprocess.run(
        ['git', '-C', str(ROOT), 'rev-parse', 'HEAD'],
        check=True, capture_output=True, text=True).stdout.strip()
    pin = (ROOT / 'lib/src/internals/library/libmpv_release.dart').read_text(encoding='utf-8')
    release = os.environ.get('MAK_LIBMPV_RELEASE') or re.search(r"libmpvRelease = '([^']*)'", pin)[1]
    return {'libmpv': release, 'kit': kit, 'build': os.environ.get('MAK_BUILD', '')}


def said(log):
    """The announced ids and the cases of the last run in a log, or None."""
    text = Path(log).read_text(encoding='utf-8', errors='replace')
    starts = list(re.finditer(r'MAK_CASES ([A-Za-z0-9_,-]+)', text))
    if not starts:
        return None
    announced = starts[-1][1].split(',')
    cases = {}
    for m in re.finditer(r'MAK_CASE (?=\{)', text[starts[-1].end():]):
        try:
            case, _ = json.JSONDecoder().raw_decode(text, starts[-1].end() + m.end())
        except ValueError:
            print(f'::warning::a line of a case is cut in {log}')
            continue
        cases[case['id']] = case
    return announced, cases


def main(platform, logs):
    if platform not in [row[0] for row in rows('case_platforms.tsv', 3)]:
        sys.exit(f'::error::{platform} is not in test/case_platforms.tsv')
    runs = [run for log in logs if Path(log).is_file() and (run := said(log))]
    announced, cases = runs[-1] if runs else ([], {})
    report = {'format': 1, 'platform': platform, **under_test(),
              'announced': announced, 'cases': list(cases.values())}
    Path(f'cases-{platform}.json').write_text(json.dumps(report, indent=1) + '\n', encoding='utf-8')

    listed = {what for p, what, *_ in rows('expected_skips.tsv', 4) if p == platform and '.' not in what}
    red = [] if announced else ['no case was announced']
    lines = []
    for i in announced:
        case = cases.get(i)
        result = case['result'] if case else 'never'
        if result == 'skip' and i not in listed:
            result = 'skip, not in expected_skips.tsv'
        elif result == 'pass' and i in listed:
            result = 'ran, and expected_skips.tsv lists it'
        elif result == 'skip':
            result = '-'
        why = case['why'] if case else 'announced, and nothing after'
        lines.append(f'{i:5} {result:6} {case["ms"] / 1000 if case else 0:6.1f} s  {why.splitlines()[0] if why else ""}')
        if result not in ('pass', '-'):
            red.append(f'{i} {case["name"] if case else ""}: {result}. {why}')
    print(f'Cases on {platform}, libmpv {report["libmpv"]}')
    print('\n'.join(lines))
    if summary := os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(summary, 'a', encoding='utf-8') as f:
            f.write(f'### Cases on {platform}\n\n```\n' + '\n'.join(lines) + '\n```\n')
    for line in red:
        print('::error title=Cases on ' + platform + '::' + line.replace('%', '%25').replace('\n', '%0A'))
    return 1 if red else 0


if __name__ == '__main__':
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    sys.stdout.reconfigure(encoding='utf-8')
    sys.exit(main(sys.argv[1], sys.argv[2:]))
