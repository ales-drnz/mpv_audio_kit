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
xcrun simctl install "$udid" test_app/build/ios/iphonesimulator/Runner.app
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
    px=$(perl -e "print $x + $1 * $w / 800"); py=$(perl -e "print $y + $h - (480 - $2) * $w / 800"); args+=("$px" "$py"); shift 2
  done
  echo "window $x $y $w $h, touch ${args[*]}"
  "$CAR_DIR/touch" "${args[@]}"
}
menu 'return {name, position, size} of every window'
xcrun simctl io "$udid" enumerate | grep -A8 "Screen ID" | grep -E "ID|Name|Type|Size"
shot 1-start 15
xcrun simctl launch "$udid" com.apple.Preferences > /dev/null
shot 2-background 5
# The button at the bottom left goes from the dashboard to the icons and back.
touch_car 40 440; shot 3-home-button
touch_car 40 440; shot 4-home-button-again
touch_car 650 240 200 240; shot 5-next-page
touch_car 650 240 200 240; shot 6-page-after
osascript -e 'tell application "System Events" to tell process "Simulator" to return entire contents of (first window whose name contains "CarPlay")' 2>&1 | head -c 4000
cp "$CAR_DIR/log.txt" "$out/log.txt"
