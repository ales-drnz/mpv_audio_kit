#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# The test suite on a developer's machine, in parts that run together:
# every test file goes to one part, and the parts share the cores.
#
# flutter test compiles each file into TMPDIR and hangs with no error when
# that fills up (a /tmp in memory does). The parts take a directory of
# their own under ~/.cache, and nothing starts, or goes on, with less than
# MAK_TEST_MIN_FREE_MB (3000) free there.
#
#   scripts/test_parallel.sh [-p parts] [flutter test arguments]
#
#   scripts/test_parallel.sh                 -x network, in 4 parts
#   scripts/test_parallel.sh -p 2 -t network
#
# Exits with 0 when every part is green, else 1 with the tests that failed.
# The logs of a red run stay in the directory it prints.
set -uo pipefail
cd "$(dirname "$0")/.."

parts=4
if [[ "${1:-}" == -p ]]; then
  parts="${2:-}"
  [[ "$parts" =~ ^[1-9][0-9]*$ ]] || { echo "-p wants a number, not '$parts'" >&2; exit 2; }
  shift 2
fi
[ $# -gt 0 ] || set -- -x network

min_free="${MAK_TEST_MIN_FREE_MB:-3000}"
base="${XDG_CACHE_HOME:-$HOME/.cache}/mpv_audio_kit-tests"
mkdir -p "$base"
free_mb() { df -Pm "$base" | awk 'NR == 2 { print $4 }'; }
if [ "$(free_mb)" -lt "$min_free" ]; then
  echo "$base has $(free_mb) MB free, less than $min_free: nothing was run" >&2
  exit 1
fi
work="$(mktemp -d "$base/run-XXXXXX")"
mkdir "$work/tmp"

pids=()
# The parts and what they started: a flutter test leaves its tester behind
# when only the shell above it goes.
stop() {
  local pid
  for pid in "${pids[@]}"; do kill -TERM -- "-$pid" 2> /dev/null; done
}
trap 'stop; rm -rf "$work/tmp"' EXIT
trap 'exit 130' INT TERM

cores="$(getconf _NPROCESSORS_ONLN)"
jobs=$((cores * 3 / 4 / parts))
[ $jobs -ge 1 ] || jobs=1
# No mapfile: the bash of macOS (3.2) has none, and with no file every part
# was skipped and the run was green.
files=()
while IFS= read -r file; do files+=("$file"); done \
  < <(find test -name '*_test.dart' | LC_ALL=C sort)
if [ ${#files[@]} -eq 0 ]; then
  echo "no test file under test: nothing was run" >&2
  exit 1
fi
echo "${#files[@]} files in $parts parts, $jobs at a time in each; logs in $work"

# One pub get, before the parts would each start their own.
flutter pub get > "$work/pub.log" 2>&1 || { cat "$work/pub.log" >&2; exit 1; }

# Each part in a process group of its own, for stop().
set -m
for ((p = 0; p < parts; p++)); do
  part=()
  for ((i = p; i < ${#files[@]}; i += parts)); do part+=("${files[i]}"); done
  [ ${#part[@]} -gt 0 ] || continue
  mkdir "$work/tmp/$p"
  TMPDIR="$work/tmp/$p" flutter test --no-pub -r expanded -j "$jobs" "$@" "${part[@]}" \
    > "$work/part$p.log" 2>&1 < /dev/null &
  pids+=($!)
done
set +m

while [ -n "$(jobs -r)" ]; do
  if [ "$(free_mb)" -lt $((min_free / 3)) ]; then
    echo "$base is down to $(free_mb) MB: stopped" >&2
    exit 1
  fi
  sleep 1
done

red=0
for p in "${!pids[@]}"; do
  wait "${pids[p]}"
  rc=$?
  # 79: no test of the part is left after the tags.
  [ $rc = 0 ] || [ $rc = 79 ] || red=1
  echo "part $p: exit $rc, $(grep -E '^[0-9]+:[0-9]+ ' "$work/part$p.log" | tail -1)"
done
grep -hE '\[E\]$' "$work"/part*.log | sed -E 's/^[0-9:]+ [^:]*: /failed: /' | sort -u
[ $red = 1 ] || rm -rf "$work"
exit $red
