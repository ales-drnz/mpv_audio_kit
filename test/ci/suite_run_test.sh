#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# scripts/ci/suite_run.py with an app written here, which passes, skips, fails,
# wants a process of its own, ends in a test, hangs in one or never connects.
#
#   bash test/ci/suite_run_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

# The tests of the app, numbered from 1, each with what it does.
cat > "$scratch/app.py" <<'PY'
import json, os, socket, sys, time
port, *tests = sys.argv[1:]
if tests == ['absent']:
    sys.exit(3)
host = socket.create_connection(('127.0.0.1', int(port)))
if tests[0] == 'again' and not os.path.exists('again'):
    # Android makes an activity again when the resources change: the engine
    # goes, and the next one of the same process connects.
    open('again', 'w').close()
    host.close()
    host = socket.create_connection(('127.0.0.1', int(port)))
    time.sleep(1)
    os._exit(0)
after = int(host.makefile().readline())
def say(**event):
    host.sendall((json.dumps(event) + '\n').encode())
say(type='suite', suite={'id': 0, 'path': 'test/a/b_test.dart'})
for i, what in enumerate(tests, 1):
    if i <= after:
        continue
    if what == 'fresh' and i > after + 1:
        os._exit(0)
    say(type='testStart', test={'id': i, 'suiteID': 0, 'name': what})
    if what == 'crash':
        os._exit(134)
    if what == 'hang':
        time.sleep(600)
    if what == 'fail':
        say(type='error', testID=i, error='Expected: 1\n  Actual: 2')
    if what == 'skip':
        say(type='print', testID=i, messageType='skip', message='no device')
    say(type='testDone', testID=i, result='error' if what == 'fail' else 'success', skipped=what == 'skip', hidden=False)
say(type='done', success=True)
PY
port=42777
run() { # test...
  got=0
  GITHUB_STEP_SUMMARY="$scratch/summary" python3 "$repo_root/scripts/ci/suite_run.py" --port $port --silence 2 --attach 2 --patience 1 \
    --stall "echo looked at it" --stop "${stop:-echo stopped it}" \
    "$scratch/report.jsonl" -- python3 "$scratch/app.py" $port "$@" > "$scratch/out" 2>&1 || got=$?
}
# The exit, then the counts.
said() { echo "$got $(sed -n 's/^\(.*\) starts, .*/\1/p' "$scratch/out")"; }
report() { MAK_KIT=x python3 "$repo_root/scripts/ci/skips_report.py" linux-x64 x "$scratch/report.jsonl" 2>&1 || true; }
cd "$scratch"

run one skip two
expect_eq "a run that passes" "0 1 files, 3 tests: 2 passed, 1 skipped, 0 red, 1" "$(said)"
expect_eq "the reason of a skip" 1 "$(grep -c '^skip  a/b_test.dart | skip | no device$' "$scratch/out")"
expect_eq "and in the summary" 1 "$(grep -c 'no device' "$scratch/summary")"
run one fail two
expect_eq "a test that fails" "1 1 files, 3 tests: 2 passed, 0 skipped, 1 red, 1" "$(said)"
expect_eq "why" 1 "$(grep -c '^      Expected: 1$' "$scratch/out")"
run one fresh two
expect_eq "one that wants its own process" "0 1 files, 3 tests: 3 passed, 0 skipped, 0 red, 2" "$(said)"
run one crash two
expect_eq "one that ends the process, and the next" "1 1 files, 2 tests: 2 passed, 0 skipped, 1 red, 2" "$(said)"
expect_eq "is red in the report too" 1 "$(report | grep -c 'started "crash", which never ended')"
run one hang two
expect_eq "one that hangs, and the next" "1 1 files, 2 tests: 2 passed, 0 skipped, 1 red, 2" "$(said)"
expect_eq "was looked at, and both were stopped" "1 2" "$(grep -c '^looked at it' "$scratch/out") $(grep -c '^stopped it' "$scratch/out")"
stop="echo stopped it; sleep 5" run one crash two
expect_eq "one whose stop hangs" "1 1 files, 2 tests: 2 passed, 0 skipped, 1 red, 2" "$(said)"
run again two
expect_eq "one whose first engine goes" "0 1 files, 2 tests: 2 passed, 0 skipped, 0 red, 2" "$(said)"
run absent
expect_eq "an app that never connects" "1 0 files, 0 tests: 0 passed, 0 skipped, 0 red, 3" "$(said)"
expect_eq "is no end" 1 "$(grep -c 'STOPPED SHORT' "$scratch/out")"

finish
