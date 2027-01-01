#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Runs the app of the suite (scripts/ci/suite_app.py) on the booted emulator,
# built for MAK_SUITE=10.0.2.2:41999, which is this host there. The report is
# suite.json, and emu-logs/ has logcat and the stacks of a test that hung.
#
#   scripts/ci/suite_android.sh <apk>
set -euo pipefail
apk="${1:?usage: suite_android.sh <apk>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
app=com.alesdrnz.mpv_audio_kit_test_app
mkdir -p emu-logs
timeout 30 adb root || true
sleep 2
timeout 300 adb wait-for-device
# The screen stays on, and an app that another window covers is not stopped
# (see android_emulator.sh).
adb shell svc power stayon true
adb shell settings put global cached_apps_freezer disabled || true
timeout 300 adb install -r -g "$apk"
adb logcat -c || true
adb logcat -b all -v time > emu-logs/logcat.txt 2>&1 &
logcat=$!
trap 'kill $logcat 2> /dev/null || true' EXIT
python3 "$here/suite_run.py" \
  --stop "timeout 20 adb shell am force-stop $app" \
  --stall "timeout 60 adb shell 'debuggerd -b \$(pidof $app)' >> emu-logs/hang.txt 2>&1" \
  suite.json -- timeout 60 adb shell am start -W -n "$app/.MainActivity"
