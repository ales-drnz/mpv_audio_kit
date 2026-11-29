#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Runs the test files given on stdin, one per line, in batches of
# MAK_BATCH_SIZE (100): the whole list of Test (Windows) is past the 8191
# characters of a cmd.exe command line, which flutter.bat goes through.
# Extra arguments go to each `flutter test`.
#
# Each batch writes a json report to MAK_BATCH_DIR (test-batches) and gets
# its own line in the summary, with its exit code. A batch is red when it
# exits non-zero, when its report has no end (the run stopped short), or
# when a test in it failed. One that exits non-zero with no failed test
# (exit 123 of xargs in CI 46166113707 and 45207667581, every batch green)
# runs once more with -v, for the log only: it stays red. Exit 79, no test
# to run after the tags, is green.
#
#   scripts/ci/platform_tests.sh | scripts/ci/test_batches.sh -x network
set -uo pipefail

size="${MAK_BATCH_SIZE:-100}"
out="${MAK_BATCH_DIR:-test-batches}"
mkdir -p "$out"
mapfile -t files
if [ ${#files[@]} -eq 0 ]; then
  echo "::error::test_batches: no test file on stdin"
  exit 1
fi

summary=()
red=0
for ((i = 0; i * size < ${#files[@]}; i++)); do
  batch=("${files[@]:i*size:size}")
  json="$out/batch$i.json"
  rm -f "$json"
  echo "=== batch $i: ${#batch[@]} files, ${batch[0]} to ${batch[-1]}"
  flutter test "$@" --file-reporter "json:$json" "${batch[@]}"
  rc=$?
  failed=0
  ended=0
  if [ -f "$json" ]; then
    failed=$(grep '"type":"testDone"' "$json" | grep -vc '"result":"success"' || true)
    grep -q '"type":"done"' "$json" && ended=1
  fi
  if [ $rc -eq 79 ]; then
    line="batch $i: no test to run (exit 79)"
  elif [ $rc -eq 0 ] && [ $ended -eq 1 ] && [ "$failed" -eq 0 ]; then
    line="batch $i: green"
  elif [ "$failed" -gt 0 ]; then
    line="batch $i: $failed failed test(s), exit $rc"
    red=1
  elif [ $ended -eq 0 ]; then
    line="batch $i: exit $rc, the report has no end: the run stopped short"
    red=1
  else
    line="batch $i: exit $rc with no failed test"
    red=1
    echo "::error::$line: running it again with -v, for the log"
    flutter test "$@" -v "${batch[@]}" > "$out/batch$i-verbose.log" 2>&1
    echo "the run again: exit $?, log in $out/batch$i-verbose.log"
    tail -60 "$out/batch$i-verbose.log"
  fi
  summary+=("$line")
done

echo "=== summary"
printf '%s\n' "${summary[@]}"
if [ $red -ne 0 ]; then
  echo "::error::test_batches: a batch is red, see the summary"
fi
exit $red
