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
  install-fails-once) case "$*" in *install*) [ ! -f "$FAKE_LOG.once" ] && touch "$FAKE_LOG.once" && exit 100 ;; esac; exit 0 ;;
  fails) exit 100 ;;
esac
FAKE
chmod +x "$fake"
printf '#!/usr/bin/env bash\necho "dpkg $*" >> "$FAKE_LOG.dpkg"\n' > "$scratch/dpkg"
chmod +x "$scratch/dpkg"


run() { # mode, the mirrors
  printf '%b' "${2-http://cloud/\\tpriority:1\\nhttp://archive/\\tpriority:2\\n}" > "$scratch/mirrors"
  export FAKE_APT="$1" FAKE_LOG="$scratch/log"
  : > "$FAKE_LOG"
  rm -f "$FAKE_LOG.once" "$FAKE_LOG.dpkg"
  status=0
  out="$(MAK_APT_GET="$fake" MAK_DPKG="$scratch/dpkg" MAK_APT_FIRST_SECONDS=1 MAK_APT_TRY_SECONDS=2 MAK_APT_PAUSE=0 \
    MAK_APT_MIRRORS="$scratch/mirrors" MAK_SUDO= bash "$script" pkg-a pkg-b 2>&1)" || status=$?
}

run works
expect_eq "works: exit 0" 0 "$status"
expect_eq "works: update then install" 2 "$(wc -l < "$scratch/log")"
expect_eq "works: the packages and the timeouts reach apt-get" 1 \
  "$(grep -c 'Acquire::https::Timeout=30 install -y pkg-a pkg-b' "$scratch/log")"

run hangs-once
expect_eq "a hung update: tried again, exit 0" 0 "$status"
expect_eq "a hung update: said so" 1 "$(grep -c 'ran past 1 s (try 1 of 3)' <<<"$out")"
expect_eq "a hung update: the mirror of the cloud is left out" "http://archive/" "$(cut -f1 "$scratch/mirrors")"
run hangs-once 'http://cloud/\tpriority:1\n'
expect_eq "the only mirror is never left out" "http://cloud/" "$(cut -f1 "$scratch/mirrors")"

run install-fails-once
expect_eq "an install cut short: dpkg is put back in order before the next try" \
  "dpkg --configure -a" "$(cat "$scratch/log.dpkg" 2>/dev/null)"
expect_eq "an install cut short: exit 0" 0 "$status"

run fails
expect_eq "always failing: exit 1" 1 "$status"
expect_eq "always failing: three tries" 3 "$(wc -l < "$scratch/log")"

# The workflows. An apt-get without sudo runs in a container, where the
# script is not.
direct() { grep -nE 'sudo +apt(-get)? +([^#|;&]* )?(update|install)( |$)' "$@" || true; }
printf '          sudo apt-get update\n          sudo apt-get -qq install -y ffmpeg\n' > "$scratch/bad.yml"
expect_eq "the search finds a direct call" 2 "$(direct "$scratch/bad.yml" | wc -l)"
expect_eq "every workflow installs through apt_install.sh" "" \
  "$(cd "$repo_root" && direct .github/workflows/*.yml)"

finish
