#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Runs the app of the suite (scripts/ci/suite_app.py) on an iPhone of the
# simulator, UDID. The simulator has the network of this host, so
# the app is built for MAK_SUITE=127.0.0.1:41999. The report is suite.json,
# and emu-logs/ has the log of the app, the stacks of a test that hung and
# the crash reports.
#
#   scripts/ci/suite_ios.sh <Runner.app>
set -euo pipefail
bundle="${1:?usage: suite_ios.sh <Runner.app>}"
: "${UDID:?the simulator}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
id="$(plutil -extract CFBundleIdentifier raw "$bundle/Info.plist")"
mkdir -p emu-logs
# Boots it when nobody did; the first boot on a new Mac takes five minutes.
xcrun simctl bootstatus "$UDID" -b | tail -3
xcrun simctl install "$UDID" "$bundle"
xcrun simctl spawn "$UDID" log stream --level debug --predicate 'process == "Runner"' > emu-logs/app.txt 2>&1 &
log=$!
trap 'kill $log 2> /dev/null || true; cp ~/Library/Logs/DiagnosticReports/Runner* emu-logs/ 2> /dev/null || true' EXIT
python3 "$here/suite_run.py" --attach 300 \
  --stop "xcrun simctl terminate $UDID $id || true" \
  --stall "sample \$(pgrep -f Runner.app/Runner) 5 -file emu-logs/hang.txt" \
  suite.json -- xcrun simctl launch "$UDID" "$id"
