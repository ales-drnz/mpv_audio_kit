#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Tests scripts/ci/test_batches.sh with a fake flutter whose exit code and
# json report each case sets (FAKE_RC, FAKE_REPORT).
#
#   bash test/ci/test_batches_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
script="$repo_root/scripts/ci/test_batches.sh"

fake="$scratch/bin"
mkdir -p "$fake"
cat > "$fake/flutter" <<'FAKE'
#!/usr/bin/env bash
echo "flutter $*" >> "$FAKE_LOG"
for a in "$@"; do
  case "$a" in json:*) report="${a#json:}" ;; esac
done
if [ -n "${report:-}" ]; then
  case "$FAKE_REPORT" in
    green) printf '%s\n' '{"type":"testDone","result":"success","hidden":false}' '{"type":"done","success":true}' > "$report" ;;
    red) printf '%s\n' '{"type":"testDone","result":"failure","hidden":false}' '{"type":"done","success":false}' > "$report" ;;
    short) printf '%s\n' '{"type":"testDone","result":"success","hidden":false}' > "$report" ;;
  esac
fi
exit "$FAKE_RC"
FAKE
chmod +x "$fake/flutter"

run() { # report, rc, number of files
  export FAKE_REPORT="$1" FAKE_RC="$2" FAKE_LOG="$scratch/log"
  : > "$FAKE_LOG"
  status=0
  out="$(seq 1 "$3" | sed 's/^/test\/f/; s/$/_test.dart/' |
    PATH="$fake:$PATH" MAK_BATCH_SIZE=2 MAK_BATCH_DIR="$scratch/batches" \
      bash "$script" -x network 2>&1)" || status=$?
}

run green 0 3
expect_eq "green: exit 0" 0 "$status"
expect_eq "green: two batches for three files" 2 "$(grep -c '^flutter test' "$scratch/log")"
expect_eq "green: the summary" "batch 1: green" "$(tail -1 <<<"$out")"
expect_eq "green: the tags reach flutter" 2 "$(grep -c -- '-x network' "$scratch/log")"

run red 1 2
expect_eq "a failed test: exit 1" 1 "$status"
expect_eq "a failed test: named in the summary" 1 \
  "$(grep -c 'batch 0: 1 failed test(s), exit 1' <<<"$out")"
expect_eq "a failed test: no verbose run" 0 "$(grep -c -- ' -v ' "$scratch/log")"

run green 1 2
expect_eq "exit 1, nothing failed: still red" 1 "$status"
expect_eq "exit 1, nothing failed: said so" 1 \
  "$(grep -c '^batch 0: exit 1 with no failed test' <<<"$out")"
expect_eq "exit 1, nothing failed: run again with -v" 1 "$(grep -c -- ' -v ' "$scratch/log")"

run short 0 2
expect_eq "a report with no end: red even with exit 0" 1 "$status"
expect_eq "a report with no end: said so" 1 "$(grep -c 'the report has no end' <<<"$out")"

run none 79 2
expect_eq "exit 79: green" 0 "$status"

status=0
out="$(: | bash "$script" 2>&1)" || status=$?
expect_eq "no file on stdin: red" 1 "$status"

finish
