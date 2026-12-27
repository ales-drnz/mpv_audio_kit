#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# The fingerprint of a commit: the SHA-256 of the mode, the content and the
# path of each of its files but the ones of .github/not-tested.txt, as that
# commit has them. Two commits with the same one give the tests and the
# builds the same files, whatever their history.
#
# The release gate of libmpv-scripts computes the same number from the API
# (.github/ci/release_gate.sh there): a change here is one there.
#
#   scripts/ci/fingerprint.sh [commit]          HEAD by default
set -euo pipefail
commit="${1:-HEAD}"
list="$(mktemp)"
trap 'rm -f "$list"' EXIT
git show "$commit:.github/not-tested.txt" | sed '/^#/d; /^$/d' > "$list"
[[ -s "$list" ]] || { echo "::error::$commit has an empty .github/not-tested.txt" >&2; exit 1; }
# <mode> <type> <sha>, a tab, the path.
git -c core.quotePath=off ls-tree -r --full-tree "$commit" |
  awk 'NR == FNR { out[$0]; next }
    { path = substr($0, index($0, "\t") + 1)
      for (p in out) if (path == p || (p ~ /\/$/ && index(path, p) == 1)) next
      print }' "$list" - |
  LC_ALL=C sort | sha256sum | cut -d' ' -f1
