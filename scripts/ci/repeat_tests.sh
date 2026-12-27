#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Runs the tests of the state, the position and the end of a track again and
# again, to see a defect that shows once in hundreds: one at the end of an
# A-B loop showed 7 times in 1350, on Windows alone, and no single run of the
# suite would have found it. Each round is one flutter test of the files it
# writes, MAK_LANES (3) side by side since they mostly wait on playback, and
# each calls the main() of every test file MAK_ROUND (10) times. A time
# through the files takes about a minute. It goes on until the minutes are
# over.
#
# A red is one at the first failure, whatever the count: the summary says
# how many of how many. For .github/workflows/repeat.yml.
#
#   scripts/ci/repeat_tests.sh <minutes> [test file...]
set -euo pipefail
cd "$(dirname "$0")/../.."
minutes="${1:?the minutes}"
shift
files=("$@")
if [[ ${#files[@]} == 0 ]]; then
  files=(
    test/runtime/open_playlist/auto_advance_state_order_test.dart
    test/runtime/setters/ab_loop_file_boundary_test.dart
    test/runtime/transport/completed_at_park_test.dart
    test/runtime/transport/completed_short_entries_test.dart
    test/runtime/transport/parked_position_test.dart
    test/runtime/transport/pause_in_tail_test.dart
    test/runtime/transport/position_after_pause_test.dart
    test/runtime/transport/transport_end_of_content_test.dart
  )
fi
times="${MAK_ROUND:-10}" lanes="${MAK_LANES:-3}"
out="${MAK_REPEAT_OUT:-repeat-logs}"
mkdir -p "$out"
lane_files=()
for ((lane = 1; lane <= lanes; lane++)); do lane_files+=("test/zz_repeat_${lane}_test.dart"); done
trap 'rm -f test/zz_repeat_[0-9]_test.dart' EXIT
{
  echo "import 'package:flutter_test/flutter_test.dart';"
  for i in "${!files[@]}"; do
    [[ -f "${files[$i]}" ]] || { echo "::error::no ${files[$i]}" >&2; exit 2; }
    echo "import '${files[$i]#test/}' as f$i;"
  done
  echo "void main() {"
  echo "  for (var n = 1; n <= $times; n++) {"
  for i in "${!files[@]}"; do
    echo "    group('$(basename "${files[$i]}") #\$n', f$i.main);"
  done
  echo "  }"
  echo "}"
} > "${lane_files[0]}"
for file in "${lane_files[@]:1}"; do cp "${lane_files[0]}" "$file"; done

end=$((SECONDS + minutes * 60))
round=0 red=0
while ((round == 0 || SECONDS < end)); do
  round=$((round + 1))
  log="$out/round-$round.log"
  if flutter test -r expanded --timeout 120s -j "$lanes" "${lane_files[@]}" > "$log" 2>&1; then
    tail -1 "$log"
    rm "$log"
  else
    red=$((red + 1))
    echo "::warning::round $round has a failure"
    grep -E '\[E\]' "$log" || tail -20 "$log"
  fi
done
{
  echo "### State tests again and again"
  echo
  echo "$((round * times * lanes)) times each, $red round(s) of $round with a failure."
  if ((red)); then
    echo
    echo "| times | test |"
    echo "| --: | :-- |"
    grep -hE '\[E\]' "$out"/round-*.log | sed -E 's/^[0-9:]+ [^:]*: //; s/^.*zz_repeat_[0-9]_test\.dart: //; s/ #[0-9]+//; s/ \[E\].*//' |
      sort | uniq -c | sort -rn | sed -E 's/^ *([0-9]+) (.*)$/| \1 | \2 |/' || true
  fi
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
((red == 0)) || { echo "::error::a state test failed in $red round(s) of $round"; exit 1; }
