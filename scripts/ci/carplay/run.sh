#!/usr/bin/env bash
# The Now Playing screen of CarPlay in the simulator of Xcode 26, with the
# window Simulator opens from I/O > External Displays > CarPlay.
set -uo pipefail
out="$CAR_DIR/out"; mkdir -p "$out"
bundle=com.alesdrnz.mpvAudioKitTestApp
udid=$(xcrun simctl create car "iPhone 17" com.apple.CoreSimulator.SimRuntime.iOS-26-5)
echo "udid $udid"
swiftc -O scripts/ci/carplay/touch.swift -o "$CAR_DIR/touch"
xcrun simctl bootstatus "$udid" -b > /dev/null
open -a "$(xcode-select -p)/Applications/Simulator.app" --args -CurrentDeviceUDID "$udid"
sleep 15
menu() {
  osascript <<A
tell application "Simulator" to activate
tell application "System Events" to tell process "Simulator"
  $1
end tell
A
}
menu 'return name of every menu item of menu 1 of menu bar item "I/O" of menu bar 1'
menu 'click menu item "CarPlay" of menu 1 of menu item "External Displays" of menu 1 of menu bar item "I/O" of menu bar 1'
sleep 12
xcrun simctl install "$udid" "$APP"
# The sound of the simulator does not always start: the app again until it does.
moves() { local a b; a=$(tail -1 "$CAR_DIR/at.txt" | cut -d' ' -f3); sleep 6; b=$(tail -1 "$CAR_DIR/at.txt" | cut -d' ' -f3); echo "position $a then $b"; [[ "$a" != "$b" ]]; }
system_profiler SPAudioDataType | grep -v "^$"
for start in 1 2 3 4; do
  xcrun simctl launch --terminate-running-process "$udid" "$bundle"; sleep 12
  moves && { echo "sound at start $start"; break; }
  cp "$CAR_DIR/mpv.txt" "$out/mpv-silent-$start.txt"
done
# macOS has no timeout(1).
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
shot() {
  sleep "${2:-3}"
  limit 20 screencapture -x "$out/$1-mac.png" || echo "no mac shot $1"
  limit 15 xcrun simctl io "$udid" screenshot --display=CarPlay "$out/$1-car.png" > /dev/null 2>&1 ||
    limit 15 xcrun simctl io "$udid" screenshot --display=external "$out/$1-car.png" > /dev/null 2>&1 || echo "no car shot $1"
  echo "== $1"; tail -2 "$CAR_DIR/log.txt"
}
# A point of the 800x480 of the car, in the window under its title bar.
touch_car() {
  local x y w h
  osascript -e 'tell application "Simulator" to activate'
  read -r x y w h < <(osascript -e 'tell application "System Events" to tell process "Simulator"
    set w to first window whose name contains "CarPlay"
    perform action "AXRaise" of w
    set {x, y} to position of w
    set {a, b} to size of w
    return (x as text) & " " & y & " " & a & " " & b
  end tell')
  local args=() px py
  while (($#)); do
# The screen in its frame: 400x240 at 27, 60 of a window of 454x318.
    px=$(perl -e "print $x + 27 + $1 / 2"); py=$(perl -e "print $y + 60 + $2 / 2"); args+=("$px" "$py"); shift 2
  done
  echo "window $x $y $w $h, touch ${args[*]}"
  "$CAR_DIR/touch" "${args[@]}"
}
menu 'return {name, position, size} of every window'
xcrun simctl io "$udid" enumerate | grep -A8 "Screen ID" | grep -E "ID|Name|Type|Size"
shot 1-start 15
xcrun simctl launch "$udid" com.apple.Preferences > /dev/null
shot 2-background 5
# A slow runner loses touches: each waits for what the app says, and the first
# is repeated. On the icons the button of the next track is an empty place.
said() { wc -l < "$CAR_DIR/log.txt"; }
answered() { # before, seconds
  for ((s = 0; s < $2; s++)); do (($(said) > $1)) && return 0; sleep 1; done
  return 1
}
press() { # name, x, y
  local before; before=$(said)
  touch_car "$2" "$3"
  answered "$before" 30 && echo "$1: $(tail -n +$((before + 1)) "$CAR_DIR/log.txt" | tr '\n' ';')" || echo "$1: NO ANSWER"
  shot "$1" 6
}
for try in $(seq 6); do
  before=$(said)
  touch_car 366 100; sleep 8
  ((try == 1)) && shot 3-now-playing 2
  touch_car 665 266
  answered "$before" 10 && { echo "next: answered at try $try"; break; }
done
shot 4-next 8
press 5-pause 449 266
press 6-play 449 266
press 7-previous 231 266
echo "--- all the app said"; cat "$CAR_DIR/log.txt"
cp "$CAR_DIR"/{log,at,mpv}.txt "$out/"
