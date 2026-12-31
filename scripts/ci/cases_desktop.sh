#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# The cases of every platform in test_app on this desktop, and their file for
# the release gate, cases-<platform>.json, also when a case failed.
#
#   scripts/ci/cases_desktop.sh <linux-x64 | macos-arm64 | windows-x64>
set -euo pipefail
platform="${1:?usage: cases_desktop.sh <platform>}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
run=(flutter test integration_test/cases_test.dart -d "${platform%%-*}" -r expanded
  "--dart-define=MAK_PLATFORM=$platform" "--dart-define=MAK_LIBMPV_RELEASE=${MAK_LIBMPV_RELEASE:-}")
[[ "$platform" == linux-* ]] && run=(xvfb-run -a dbus-run-session -- "${run[@]}")
status=0
(cd test_app && "${run[@]}") 2>&1 | tee cases.log || status=$?
python3 scripts/ci/case_report.py "$platform" cases.log
exit "$status"
