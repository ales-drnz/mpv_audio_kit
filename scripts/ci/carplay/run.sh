#!/usr/bin/env bash
# The Now Playing screen of CarPlay in the simulator of Xcode 26, with the
# window Simulator opens from I/O > External Displays > CarPlay.
set -uo pipefail
out="$CAR_DIR/out"; mkdir -p "$out"
bundle=com.alesdrnz.mpvAudioKitTestApp
udid=$(xcrun simctl create car "iPhone 17" com.apple.CoreSimulator.SimRuntime.iOS-26-5)
echo "udid $udid"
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
shot() {
  sleep "${2:-4}"
  timeout 20 screencapture -x "$out/$1-mac.png" || echo "no mac shot $1"
  for d in external wireless0 external-0; do
    timeout 10 xcrun simctl io "$udid" screenshot --display="$d" "$out/$1-$d.png" > /dev/null 2>&1 || rm -f "$out/$1-$d.png"
  done
  echo "== $1"; tail -2 "$CAR_DIR/log.txt"
}
menu 'return {name, position, size} of every window'
xcrun simctl io "$udid" enumerate | grep -A8 "Screen ID" | grep -E "Name|Type|Size"
shot 1-home 20
xcrun simctl launch "$udid" com.apple.Preferences > /dev/null
shot 2-background 6
cp "$CAR_DIR/log.txt" "$out/log.txt"
xcrun simctl spawn "$udid" log show --last 3m --style compact --predicate 'process == "CarPlay" OR process == "mediaremoted"' 2>/dev/null | tail -400 > "$out/system.txt"
