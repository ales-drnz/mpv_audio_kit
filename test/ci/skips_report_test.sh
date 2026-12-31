#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# scripts/ci/skips_report.py on reports written here, in a copy of the files
# it reads.
#
#   bash test/ci/skips_report_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

kit="$scratch/kit"
mkdir -p "$kit/scripts/ci" "$kit/test" "$kit/lib/src/internals/library"
cp "$repo_root"/scripts/ci/{case,skips}_report.py "$kit/scripts/ci/"
echo "const String libmpvRelease = 'r9';" > "$kit/lib/src/internals/library/libmpv_release.dart"
printf 'pc\trequired\twhy\n' > "$kit/test/case_platforms.tsv"
printf 'pc\ta/one_test.dart\tgroup first\twhy\npc\tb_test.dart\t*\twhy\npc\td_test.dart\ts\tsometimes: a slow host\npc\tC1\t*\ta case\n' > "$kit/test/expected_skips.tsv"
cd "$scratch"
export MAK_KIT=0123456789012345678901234567890123456789 MAK_BUILD=77

# A report: file, name and whether it skipped, for each test.
write() { # out, "file|name|skipped"...
  python3 - "$@" <<'PY'
import json, sys
out, *tests = sys.argv[1:]
with open(out, 'w') as f:
    print('a line of flutter', file=f)
    for i, t in enumerate(tests):
        file, name, skipped = t.split('|')
        for e in ({'type': 'suite', 'suite': {'id': i, 'path': file}},
                  {'type': 'testStart', 'test': {'id': i, 'suiteID': i, 'name': name}},
                  {'type': 'testDone', 'testID': i, 'hidden': False, 'skipped': skipped == 'true'}):
            print(json.dumps(e), file=f)
    print('{"type":"done"}', file=f)
PY
}
report() { # name, expected exit, report...
  local name=$1 want=$2 got=0
  shift 2
  python3 "$kit/scripts/ci/skips_report.py" pc suite "$@" > out.txt 2>&1 || got=$?
  expect_eq "$name" "$want" "$got"
}
skips() { python3 -c "import json;print(*[(s['file'],s['test'],s['count']) for s in json.load(open('skips-suite.json'))['skips']])"; }

write a.json '/x/test/a/one_test.dart|group first|true' 'D:\x\test\b_test.dart|p|true' \
  'D:\x\test\b_test.dart|q|true' '/x/test/c_test.dart|r|false'
report "the skips that are listed" 0 a.json
expect_eq "are counted by row" "('a/one_test.dart', 'group first', 1) ('b_test.dart', '*', 2)" "$(skips)"
write b.json '/x/test/a/one_test.dart|group second|true'
report "one that is not listed is red" 1 b.json
write c.json '/x/test/a/one_test.dart|group first|false'
report "a listed one that ran is red" 1 c.json
write e.json '/x/test/d_test.dart|s|false'
report "one of the host may run" 0 e.json
write e.json '/x/test/d_test.dart|s|true'
report "or skip" 0 e.json
write d.json '/x/test/a/one_test.dart|group second|false'
report "one that another report of the job ran is none" 0 b.json d.json
expect_eq "and leaves nothing" "" "$(skips)"
report "a report that is not there is red" 1 no.json
grep -v '"done"' d.json > cut.json
report "one without an end too" 1 cut.json
grep -v testDone d.json > cut.json
report "a test that never ended is red" 1 cut.json
expect_eq "and named" 1 "$(grep -c 'a/one_test.dart started "group second", which never ended' out.txt)"

finish
