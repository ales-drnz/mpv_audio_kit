#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# test/web/flutter_test.sh with a flutter written here.
#
#   bash test/ci/compile_error_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

mkdir "$scratch/bin"
cat > "$scratch/bin/flutter" <<'SH'
#!/usr/bin/env bash
echo "$*"
case "$FAKE" in
  broken)
    echo "org-dartlang-app:///web/a_test.dart:18:8: Error: File not found"
    echo "web/b_test.dart:3:1: Error: Method not found" >&2
    sleep 60 & # The browser.
    echo "$!" > "$FAKE_PID"
    wait ;;
  *)
    echo "00:01 +0: Error: in the name of a test"
    exit "$FAKE" ;;
esac
SH
chmod +x "$scratch/bin/flutter"
export PATH="$scratch/bin:$PATH" FAKE_PID="$scratch/pid" MAK_COMPILE_ERROR_QUIET=1
run() { # what flutter does
  code=0
  out="$(FAKE="$1" bash "$repo_root/test/web/flutter_test.sh" --wasm 'a b')" || code=$?
}

run 0
expect_eq "a green run" "0 --wasm a b" "$code $(sed -n 's/^test //p' <<<"$out")"
run 3
expect_eq "a red one keeps its code" 3 "$code"
began=$SECONDS
run broken
expect_eq "a compile error is red" 1 "$code"
expect_eq "at once" yes "$( ((SECONDS - began < 20)) && echo yes)"
expect_eq "with each of its lines" 2 "$(grep -c 'a_test.dart:18:8: Error\|b_test.dart:3:1: Error' <<<"$out")"
sleep 1
expect_eq "and the browser is gone" gone "$(kill -0 "$(cat "$FAKE_PID")" 2> /dev/null && echo there || echo gone)"

finish
