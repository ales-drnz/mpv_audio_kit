#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# The Now Playing screen of CarPlay, in the window the iOS simulator has for
# it: the texts, the cover and the position a driver sees, and the buttons of
# the car on the player. The app is test_app/lib/carplay_entry.dart, built for
# the simulator with CAR_DIR. For the job CarPlay of ci.yml, which has the
# right to click (Accessibility) and an Xcode 26: the simulator of Xcode 27
# has no CarPlay any more.
#
# What is read is the picture of the car, by carplay_screen.swift, and the
# commands the app says it got. A slow machine loses touches, so one that
# nothing answers is made again, three times at most. Its screen can also stay
# black for minutes, until it is closed and opened again, or take no touch at
# all, until the phone starts again. When that is not enough nothing of ours was
# tried, and the last line says so for the release checks of libmpv-scripts.
#
# The pictures and the log of mpv are left in CAR_DIR/out. The two tracks are
# ten minutes of silence with a cover of one colour each:
#   ffmpeg -f lavfi -i color=green:s=96x96 -frames:v 1 cover.png
#   ffmpeg -f lavfi -i anullsrc=r=8000:cl=mono:d=600 -i cover.png \
#     -map 0 -map 1 -c:v copy -disposition:v attached_pic \
#     -metadata title="Morning mix" -metadata artist="Artist 1" \
#     -metadata album="Car test" car_1.flac
#
#   CAR_DIR=/tmp/car bash scripts/ci/carplay.sh <Runner.app>
set -euo pipefail
app="$1"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="$CAR_DIR/out"
mkdir -p "$out"
cp "$here"/../../test/fixtures/car_{1,2}.flac "$CAR_DIR/"
: > "$CAR_DIR/commands.txt"
wait="${MAK_CAR_WAIT:-30}" # seconds for the car or the app to follow

udid="$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
r = [r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and r["version"].startswith("26.") and r["platform"] == "iOS"]
print(max(r, key=lambda r: [int(n) for n in r["version"].split(".")])["identifier"])' |
  xargs xcrun simctl create car "iPhone 17")"
swiftc -O "$here/carplay_screen.swift" -o "$CAR_DIR/screen"
trap 'cp "$CAR_DIR"/{commands,mpv}.txt "$out/" 2> /dev/null || true' EXIT

simulator() {
  osascript -e 'tell application "Simulator" to activate' \
    -e "tell application \"System Events\" to tell process \"Simulator\" to $1"
}
# Every second until the command is true, for $1 seconds and three times at
# least: one picture can take 20 of them.
within() {
  local end=$((SECONDS + $1)) tries=0
  shift
  until "$@"; do
    tries=$((tries + 1))
    ((SECONDS < end || tries < 3)) || return 1
    sleep 1
  done
}
# The screen of the car in words: see keeps it in $screen. A picture can
# fail, or not come back: macOS has no timeout(1).
pictures=0
see() {
  pictures=$((pictures + 1))
  local png
  png="$out/$(printf %03d "$pictures").png"
  perl -e 'alarm 20; exec @ARGV' xcrun simctl io "$udid" screenshot --display=external "$png" > /dev/null 2>&1 || true
  screen="$("$CAR_DIR/screen" read "$png" 2> /dev/null || true)"
  echo "$pictures: $screen"
}
red() { echo "::error title=CarPlay::$*"; exit 1; }
# A picture that did not come says nothing of the car, so it is taken again.
# One of a wrong screen, or a black one, is judged as it is.
look() {
  local try
  for try in 1 2 3 4 5; do
    see
    [[ -z "$screen" ]] || return 0
  done
  red 'no picture of the car came, in five tries'
}
shows() { # each text
  look
  local text
  for text in "$@"; do [[ " | $screen | " == *" | $text | "* ]] || return 1; done
}
# The time left of the track: the other one can be read with a stray sign.
at() { grep -oE -- '-[0-9]+:[0-9]{2}' <<< "$screen" | head -1 || true; }
timed() { look && [[ -n "$(at)" ]]; }
moved_from() { timed && [[ "$(at)" != "$1" ]]; }
read_time() { within "$wait" timed || red "no time left on the car, which shows \"$screen\""; }
icons() { [[ "$screen" == *Calendar* && "$screen" == *Messages* ]]; }

# A point of the 800x480 of the car. Its window shows it at half the size, 27
# points from the left and 60 from the top.
window=''
find_window() {
  window="$(simulator 'tell (first window whose name contains "CarPlay")
    perform action "AXRaise"
    set {x, y} to position
    return (x as text) & " " & y
  end tell')"
}
touch_car() {
  local x y
  within "$wait" find_window || return 1
  read -r x y <<< "$window"
  "$CAR_DIR/screen" touch $((x + 27 + $1 / 2)) $((y + 60 + $2 / 2))
}
got() { (($(grep -c . "$CAR_DIR/commands.txt") > $1)); }
press() { # the command the app must get, x, y
  local before try
  before="$(grep -c . "$CAR_DIR/commands.txt" || true)"
  for try in 1 2 3; do
    touch_car "$2" "$3" || continue
    if within $((wait / 2)) got "$before"; then
      [[ "$(tail -n +$((before + 1)) "$CAR_DIR/commands.txt")" == "MediaSessionCommand.$1" ]] ||
        red "$1 reached the app as $(tail -n +$((before + 1)) "$CAR_DIR/commands.txt" | tr '\n' ' ')"
      echo "ok: $1 reached the app, touch $try"
      return
    fi
  done
  red "$1 never reached the app, in three touches"
}
expect() { # what, then the texts
  local what="$1"
  shift
  within "$wait" shows "$@" || red "$what: the car shows \"$screen\", not $*"
  echo "ok: $what"
}

home() { see && icons; }
now_playing() { see && [[ -n "$screen" && "$screen" != none ]] && ! icons; }
external() { # menu item
  within 90 simulator "click menu item $1 of menu 1 of menu item \"External Displays\" of menu 1 of menu bar item \"I/O\" of menu bar 1"
}
open_home() {
  local try
  for try in 1 2 3 4; do
    external '"CarPlay"' && within $((wait * 2)) home && return
    echo "the screen of the car stays black, $try; load $(uptime | sed 's/.*averages*: //')"
    external 1 || true # the first item closes it
    sleep 5
  done
  return 1
}
open_now_playing() {
  local try
  xcrun simctl bootstatus "$udid" -b > /dev/null
  xcrun simctl install "$udid" "$app" || return 1
  open -a "$(xcode-select -p)/Applications/Simulator.app" --args -CurrentDeviceUDID "$udid"
  open_home || return 1
  # The app plays, and another one is in front, as on the phone of a driver.
  xcrun simctl launch "$udid" com.alesdrnz.mpvAudioKitTestApp || return 1
  sleep 10
  xcrun simctl launch "$udid" com.apple.Preferences || return 1
  for try in 1 2 3; do
    touch_car 366 100 || return 1 # the icon of Now Playing
    within $((wait / 3)) now_playing && return
    echo "touch $try opened nothing"
  done
  return 1
}
opened=''
for round in 1 2; do
  if open_now_playing; then opened=1; break; fi
  echo "round $round: no Now Playing"
  osascript -e 'tell application "Simulator" to quit' || true
  xcrun simctl shutdown "$udid" || true
  sleep 5
done
[[ -n "$opened" ]] || { echo '::error::the simulator of CarPlay did not open'; exit 1; }

# A slow machine has shown Now Playing with nothing in it for 33 s, while the
# app played.
wait=$((wait * 3)) expect 'the texts and the cover of the first track' green 'Morning mix' 'Artist 1' 'Car test'
read_time
from="$(at)"
within "$wait" moved_from "$from" || red "the position stays at $from"
echo 'ok: the position moves'

press next 665 266
expect 'next goes to the second track' red 'Road trip' 'Artist 2' 'Car test'

press pause 449 266
sleep 3
look # the car follows the app late on a slow machine: this one is not judged
read_time
paused="$(at)"
sleep 5
read_time
[[ "$(at)" == "$paused" ]] || red "paused at $paused, the car shows $(at)"
echo 'ok: pause stops the position'

press play 449 266
within "$wait" moved_from "$paused" || red "played again, the car stays at $paused"
echo 'ok: play moves it again'

press previous 231 266
expect 'previous goes back to the first track' green 'Morning mix' 'Artist 1' 'Car test'
echo 'CarPlay: all as it should be'
