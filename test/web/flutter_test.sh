#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

# `flutter test` for a browser, which a compile error ends: flutter test
# prints it and then waits for a page that never loads. The errors that follow
# the first are printed too, until 10 s pass without a line.
#
#   test/web/flutter_test.sh --platform chrome --wasm test/web
set -euo pipefail
quiet="${MAK_COMPILE_ERROR_QUIET:-10}"
lines="$(mktemp -u)"
mkfifo "$lines"
# A process group of its own, which has the browser in it.
set -m
flutter test "$@" > "$lines" 2>&1 < /dev/null &
tests=$!
set +m
trap 'kill -- -"$tests" 2> /dev/null || true; rm -f "$lines"' EXIT
error='^[^ ]+\.dart:[0-9]+:[0-9]+: Error: '
exec 3< "$lines"
while IFS= read -r line <&3; do
  printf '%s\n' "$line"
  [[ "$line" =~ $error ]] || continue
  while IFS= read -r -t "$quiet" line <&3; do printf '%s\n' "$line"; done
  echo "::error::A browser test does not compile."
  exit 1
done
wait "$tests"
