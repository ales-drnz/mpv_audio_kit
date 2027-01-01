#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Tests scripts/ci/red_alone.py, which runs the red files of a job again, on
# a report written here and a flutter that is red for one file.
#
#   bash test/ci/red_alone_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
mkdir "$scratch/bin"
cat > "$scratch/bin/flutter" <<'SH'
#!/bin/sh
echo "$*" >> "$CALLS"
case "$*" in *b_test.dart) exit 1 ;; esac
SH
chmod +x "$scratch/bin/flutter"
export PATH="$scratch/bin:$PATH" CALLS="$scratch/calls"

# A report with these files, each as name:result.
report() {
  local id=0 spec
  : > "$CALLS"
  for spec in "$@"; do
    id=$((id + 1))
    printf '{"type":"suite","suite":{"id":%d,"path":"/w/kit/test/x/%s_test.dart"}}\n' "$id" "${spec%:*}"
    printf '{"type":"testStart","test":{"id":%d,"name":"t","suiteID":%d}}\n' "$id" "$id"
    printf '{"type":"testDone","testID":%d,"result":"%s","hidden":false}\n' "$id" "${spec#*:}"
  done > "$scratch/report.json"
}
again() { python3 "$repo_root/scripts/ci/red_alone.py" "$scratch/report.json" -x alone; }

report a:failure b:error c:success
expect_eq "the red files are told apart" \
  "::notice title=green alone::test/x/a_test.dart ::notice title=red alone::test/x/b_test.dart" \
  "$(again | paste -sd' ' -)"
expect_eq "each by itself, with the arguments of the job" \
  "test -j 1 -x alone test/x/a_test.dart,test -j 1 -x alone test/x/b_test.dart" "$(paste -sd, - < "$CALLS")"
report a:success
expect_eq "nothing red, nothing run" "" "$(again; cat "$CALLS")"
report d:failure e:failure f:failure g:failure h:failure i:failure j:failure k:failure l:failure
expect_eq "a job all red is not run again" "9 red files: not run again" "$(again; cat "$CALLS")"
finish
