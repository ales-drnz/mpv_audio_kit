#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# scripts/ci/case_report.py on logs written here, in a copy of the files it
# reads.
#
#   bash test/ci/case_report_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

kit="$scratch/kit"
mkdir -p "$kit/scripts/ci" "$kit/test" "$kit/lib/src/internals/library"
cp "$repo_root/scripts/ci/case_report.py" "$kit/scripts/ci/"
echo "const String libmpvRelease = 'r9';" > "$kit/lib/src/internals/library/libmpv_release.dart"
printf '# a comment\ntv\trequired\twhy\n' > "$kit/test/case_platforms.tsv"
printf 'tv\tC2\t*\tnot on this TV\nphone\tC1\t*\tof another one\n' > "$kit/test/expected_skips.tsv"
cd "$scratch"
export MAK_KIT=0123456789012345678901234567890123456789 MAK_BUILD=77
unset GITHUB_STEP_SUMMARY MAK_LIBMPV_RELEASE

line() { # id, result
  echo "I/flutter ( 12): MAK_CASE {\"id\":\"$1\",\"name\":\"n$1\",\"result\":\"$2\",\"why\":\"w\\u00e8\\nmore\",\"ms\":1500}"
}
report() { # expected exit, log...
  local want=$1 got=0
  shift
  python3 "$kit/scripts/ci/case_report.py" tv "$@" > out.txt 2>&1 || got=$?
  expect_eq "exit $want: $(tail -1 "$1" | cut -c1-60)" "$want" "$got"
}
field() { python3 -c "import json;r=json.load(open('cases-tv.json'));print($1)"; }

{ echo 'x MAK_CASES C1,C2'; line C1 pass; line C2 skip; line C1 pass; echo MAK_CASES_END; } > good.log
report 0 good.log
expect_eq "the file" "tv r9 77 C1,C2 pass skip 1500" "$(field \
  "r['platform'],r['libmpv'],r['build'],','.join(r['announced']),*[c['result'] for c in r['cases']],r['cases'][0]['ms']")"
expect_eq "the commit" "$MAK_KIT" "$(field "r['kit']")"

{ echo 'MAK_CASES C1,C2'; line C1 fail; line C2 skip; } > fail.log
report 1 fail.log
# The last try counts, and only what came after its announcement.
report 0 fail.log good.log
report 1 good.log fail.log
{ cat good.log; echo 'MAK_CASES C1,C2'; line C2 skip; } > died.log
report 1 died.log
expect_eq "a case that never ended is told" 1 "$(grep -c '^C1 *never' out.txt)"
expect_eq "and is in the file as announced only" "['C2']" "$(field "[c['id'] for c in r['cases']]")"
{ echo 'MAK_CASES C1,C2'; line C1 skip; line C2 skip; } > skip.log
report 1 skip.log
{ echo 'MAK_CASES C1,C2'; line C1 pass; line C2 pass; } > ran.log
report 1 ran.log
{ echo 'MAK_CASES C1,C2'; line C2 skip; echo 'MAK_CASE {"id":"C1","na'; } > cut.log
report 1 cut.log
echo 'the app never started' > none.log
report 1 none.log
expect_eq "a file is left all the same" "[]" "$(field "r['announced']")"

got=0
python3 "$kit/scripts/ci/case_report.py" radio good.log > out.txt 2>&1 || got=$?
expect_eq "a platform of no table is refused" 1 "$got"

finish
