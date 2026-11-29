#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Tests scripts/ci/apt_install.sh with a fake apt-get that hangs, fails or
# works as FAKE_APT says.
#
#   bash test/ci/apt_install_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
script="$repo_root/scripts/ci/apt_install.sh"

fake="$scratch/apt-get"
cat > "$fake" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_LOG"
n=$(wc -l < "$FAKE_LOG")
case "$FAKE_APT" in
  works) exit 0 ;;
  hangs-once) [ "$n" -eq 1 ] && sleep 30; exit 0 ;;
  fails) exit 100 ;;
esac
FAKE
chmod +x "$fake"


run() { # mode
  export FAKE_APT="$1" FAKE_LOG="$scratch/log"
  : > "$FAKE_LOG"
  status=0
  out="$(MAK_APT_GET="$fake" MAK_APT_TRY_SECONDS=2 MAK_APT_PAUSE=0 bash "$script" pkg-a pkg-b 2>&1)" || status=$?
}

run works
expect_eq "works: exit 0" 0 "$status"
expect_eq "works: update then install" 2 "$(wc -l < "$scratch/log")"
expect_eq "works: the packages and the timeouts reach apt-get" 1 \
  "$(grep -c 'Acquire::https::Timeout=30 install -y pkg-a pkg-b' "$scratch/log")"

run hangs-once
expect_eq "a hung update: tried again, exit 0" 0 "$status"
expect_eq "a hung update: said so" 1 "$(grep -c 'ran past 2 s (try 1 of 3)' <<<"$out")"

run fails
expect_eq "always failing: exit 1" 1 "$status"
expect_eq "always failing: three tries" 3 "$(wc -l < "$scratch/log")"

finish
