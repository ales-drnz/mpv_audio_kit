#!/usr/bin/env python3
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
"""Runs the red files of a job again, one at a time with nothing beside
them, and says of each "green alone" or "red alone": whether the file is
red, or only beside the others. The job stays red either way: this only
tells where to look. Past MOST files the cause is not the neighbours, and
nothing is run.

  red_alone.py <json report of flutter test> [argument of flutter test]...
"""
import json
import re
import subprocess
import sys
from pathlib import Path

MOST = 8


def red_files(report):
    paths, suites, red = {}, {}, set()
    for line in Path(report).read_text(encoding='utf-8', errors='replace').splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        kind = event.get('type') if isinstance(event, dict) else None
        if kind == 'suite':
            paths[event['suite']['id']] = event['suite']['path'] or ''
        elif kind == 'testStart':
            suites[event['test']['id']] = paths.get(event['test']['suiteID'], '')
        elif kind == 'testDone' and event['result'] != 'success':
            red.add(re.sub(r'^.*?(?:^|/)test/', 'test/', suites[event['testID']].replace('\\', '/')))
    return sorted(red - {''})


if __name__ == '__main__':
    red = red_files(sys.argv[1])
    if len(red) > MOST:
        print(f'{len(red)} red files: not run again')
        red = []
    for file in red:
        try:
            green = subprocess.run(['flutter', 'test', '-j', '1', *sys.argv[2:], file],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT, timeout=180).returncode == 0
        except subprocess.TimeoutExpired:
            green = False
        print(f"::notice title={'green' if green else 'red'} alone::{file}", flush=True)
