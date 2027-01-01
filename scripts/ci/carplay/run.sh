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
xcrun simctl launch "$udid" "$bundle"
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
touch_car 366 100; shot 3-touch 4
# The same point by System Events, which the runner lets in.
point=$(osascript -e 'tell application "System Events" to tell process "Simulator"
    set w to first window whose name contains "CarPlay"
    set {x, y} to position of w
    return ((x + 27 + 183) as integer as text) & ", " & ((y + 60 + 50) as integer as text)
  end tell'); echo "click at $point"
menu "click at {$point}"; shot 4-click 4
# The focus is on Messages, as with the knob of a car: one to the right.
menu 'perform action "AXRaise" of (first window whose name contains "CarPlay")'
menu 'key code 124'; shot 5-right 2
menu 'key code 36'; shot 6-return 4
osascript -e 'tell application "System Events" to tell process "Simulator" to return entire contents of (first window whose name contains "CarPlay")' 2>&1 | head -c 4000
cp "$CAR_DIR/log.txt" "$out/log.txt"
