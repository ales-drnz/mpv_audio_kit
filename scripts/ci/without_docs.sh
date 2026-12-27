#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Deletes the files of .github/not-tested.txt from the checkout of a job
# that tests or builds: the list says nothing there reads them, and a test
# that does then fails. Only on CI, where the checkout is thrown away.
#
#   scripts/ci/without_docs.sh
set -euo pipefail
[[ "${CI:-}" == true ]] || { echo "without_docs.sh deletes files: only on CI" >&2; exit 2; }
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
sed '/^#/d; /^$/d' .github/not-tested.txt | tr -d '\r' | while read -r path; do
  rm -rf -- "./$path"
done
