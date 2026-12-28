#!/usr/bin/env bash
#
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# What playback, the spectrum and an analysis cost on an Android phone: CPU,
# battery and time. Connect one phone with USB debugging, unlock it, and run
# this. It takes about 8 minutes and plays a quiet tone.
#
# The battery is Android's own estimate for the app (dumpsys batterystats),
# with the phone told that it is unplugged. The cable goes on charging it, so
# the battery's level says nothing.
#
# Usage: scripts/phone_cost.sh [seconds of each state, 60]

set -euo pipefail
cd "$(dirname "$0")/.."

seconds=${1:-60}
app=com.alesdrnz.mpv_audio_kit_test_app
remote=/data/local/tmp/mak_phone_cost
adb=$(command -v adb || echo "${ANDROID_HOME:-$HOME/Android/Sdk}/platform-tools/adb")

device=$("$adb" devices | awk '$2 == "device" { print $1 }')
if [[ $(wc -w <<<"$device") -ne 1 ]]; then
  echo "one phone must be connected and allow USB debugging, found: ${device:-none}" >&2
  exit 1
fi
on_phone() { "$adb" -s "$device" shell "$@" </dev/null; }

tracks=$(mktemp -d)
cleanup() {
  on_phone "dumpsys battery reset; rm -rf $remote" || true
  rm -rf "$tracks"
}
trap cleanup EXIT

tone="aevalsrc=0.05*sin(2*PI*220*t)*(1+sin(2*PI*0.3*t))+0.005*random(0)|0.05*sin(2*PI*330*t)+0.005*random(1):s=44100:d=600"
ffmpeg -v error -f lavfi -i "$tone" -c:a flac "$tracks/t.flac"
ffmpeg -v error -i "$tracks/t.flac" -c:a libmp3lame -b:a 256k "$tracks/t.mp3"
ffmpeg -v error -i "$tracks/t.flac" -c:a aac -b:a 256k "$tracks/t.m4a"
on_phone "rm -rf $remote; mkdir -p $remote"
"$adb" -s "$device" push "$tracks"/t.* "$remote/" >/dev/null
on_phone "chmod 755 $remote; chmod 644 $remote/*"

echo "== $(on_phone 'getprop ro.product.model; getprop ro.build.version.release; getprop ro.soc.model; getprop ro.product.cpu.abi' | tr '\r\n' '  ')"
on_phone "dumpsys battery unplug; dumpsys batterystats --reset" >/dev/null

(cd test_app && flutter drive --profile -d "$device" --keep-app-running \
  --dart-define=PHONE_COST_TRACKS="$remote" \
  --dart-define=PHONE_COST_SECONDS="$seconds" \
  --driver=test_driver/integration_test.dart \
  --target=integration_test/phone_cost_test.dart) | tee "$tracks/log" |
  grep --line-buffered -F '[phone_cost]' || { cat "$tracks/log"; exit 1; }
grep -q 'All tests passed' "$tracks/log" || { tail -40 "$tracks/log"; exit 1; }

uid=$(on_phone "cmd package list packages -U $app" | sed -n 's/.*uid:\([0-9]*\).*/\1/p')
echo "== battery, Android's estimate for the whole run"
on_phone "dumpsys batterystats --charged $app" |
  grep -iE "uid u0a$((uid - 10000)):|computed drain|time on battery:" | head -4
