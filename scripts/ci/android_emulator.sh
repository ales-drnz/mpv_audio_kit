#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Runs test_app's Android integration tests on the booted emulator, from
# test_app, for .github/workflows/devices.yml: the audiotrack ones (F277,
# F276, F278), aaudio and opensles beside it (android_outputs_test), the
# players of an exiting isolate or engine (F170), the media session through
# Media3 (media_session_test), the media keys of a remote
# (android_remote_keys_test), its service through a call
# (android_focus_foreground_test, F172) and the lists of the app in a car
# (run_car). <api> names the logs: 36-tv for
# the Android TV image, 34-wear for the Wear OS one. libmpv-scripts' check
# of the kit runs this script, and android_boot.sh, from the kit it checks
# out.
# The F278 test needs audioserver killed from the host while it plays: it
# prints "[f278] playing" when it is ready, this script then kills
# audioserver, writes f278_killed in the app's cache once a new one is up,
# and the test checks that the output comes back. That test
# runs last, so no other test meets an audioserver restarting. adb root
# restarts adbd, which cuts flutter test and logcat off the device, so it
# runs once at the start, before both. Logs go to emu-logs/. The tests get
# MAK_CI and MAK_LIBMPV_RELEASE, the release of the binary under test, so a
# fix up to that release fails instead of skipping (skipBeforeRelease).
#
#   bash ../scripts/ci/android_emulator.sh <api>
set -u
api=$1
# The platform of the cases (test/case_platforms.tsv).
case $api in
  *-tv) platform=android-tv ;;
  *-wear) platform=android-wear ;;
  *) platform=android-api$api ;;
esac
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
defines=("--dart-define=MAK_PLATFORM=$platform" --dart-define=MAK_CI=true "--dart-define=MAK_LIBMPV_RELEASE=${MAK_LIBMPV_RELEASE:?the release of the libmpv under test}")
mkdir -p emu-logs
# adb with an end: a call on a device that stopped answering waits forever
# otherwise (an adb wait-for-device once waited 94 minutes). For the calls
# that return at once; the captures and flutter test have their own.
a() { timeout 20 adb "$@"; }
# Waits for the device after adbd restarts or the emulator boots again:
# until it answers its properties, flutter sees it as "API null" and finds
# no device (seen on API 34). boot holds the boot it waited for.
ready() {
  timeout 600 adb wait-for-device || return 1
  for _ in $(seq 1 300); do
    [ "$(a shell getprop sys.boot_completed | tr -d '\r')" = 1 ] &&
      [ -n "$(a shell getprop ro.build.version.sdk | tr -d '\r')" ] && break
    sleep 1
  done
  boot=$(a shell cat /proc/sys/kernel/random/boot_id | tr -d '\r')
}
# Whether the emulator went away under the last file: adb lost it, or it
# booted again (seen on the TV image of API 36). That file then says
# nothing about the code: infra, and the next one waits for the device.
lost() {
  [ "$(a get-state 2>/dev/null)" != device ] ||
    [ "$(a shell cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r')" != "$boot" ]
}
recover() { # file
  echo "::warning::the emulator went away under $1 on API $api, emulator process $(pgrep -f qemu-system >/dev/null && echo alive || echo gone)"
  mend
}
# Whether the link to the device works: adb sees it, a shell answers and
# logcat hands over its last line. flutter test finds the app's VM service
# in logcat and talks to it over an adb forward: over a broken link a file
# hangs or fails before its tests start, whatever its code (seen on the TV
# image of API 36, where the link drops while the emulator runs on).
link_ok() {
  [ "$(timeout 10 adb get-state 2>/dev/null)" = device ] &&
    [ "$(timeout 10 adb shell echo ok 2>/dev/null | tr -d '\r')" = ok ] &&
    timeout 20 adb logcat -d -t 1 > /dev/null 2>&1
}
# The capture of logcat into emu-logs, from the device's clock on, so a
# new capture does not copy the buffer again. A capture dies with the link.
logcat_pid=''
start_logcat() {
  local since
  [ -n "$logcat_pid" ] && kill "$logcat_pid" 2> /dev/null
  since=$(timeout 10 adb shell "date '+%m-%d %H:%M:%S.000'" 2> /dev/null | tr -d '\r')
  # One -b per buffer: API 24 does not take a list.
  adb logcat -b main -b system -b crash -b events -v time ${since:+-T "$since"} >> "emu-logs/logcat-$api.txt" 2>&1 &
  logcat_pid=$!
}
# Mends a broken link: adb reconnect, then a new adb server, then the wait
# for the device. A link that works is left alone.
mend() {
  link_ok && return 0
  timeout 30 adb reconnect > /dev/null 2>&1 || true
  sleep 3
  if ! link_ok; then
    a kill-server > /dev/null 2>&1 || true
    a start-server > /dev/null 2>&1 || true
  fi
  ready
}
# Before every try: a link that works, a capture of logcat that runs, and
# nothing left of the try before (the app, the forwards of its VM service).
# A broken link is mended instead of spending a try on it. Fails when the
# link stays broken.
prepare() { # what
  if ! link_ok; then
    echo "::warning::the adb link was broken before $1 on API $api: mending it"
    mend
  fi
  { [ -n "$logcat_pid" ] && kill -0 "$logcat_pid" 2> /dev/null; } || start_logcat
  timeout 20 adb shell am force-stop $app > /dev/null 2>&1 || true
  timeout 10 adb forward --remove-all > /dev/null 2>&1 || true
  link_ok
}
app=com.alesdrnz.mpv_audio_kit_test_app
# Android stops the process of an app that another one covers for ten
# seconds, and a test stopped so hangs whatever its code: the charging screen
# of the Wear image, which comes up after a boot, once covered one
# (libmpv-scripts 52369463575). The setting is of Android 11 and later, and
# those before do not stop them.
freezer_off() {
  a shell settings put global cached_apps_freezer disabled || true
  sleep 1
  a shell dumpsys activity settings 2> /dev/null | tr -d '\r' | grep -m1 -i 'use_freezer=' || true
}
timeout 30 adb root || true
sleep 2
ready
freezer_off
echo "adb as $(a shell id -un | tr -d '\r'), API $(a shell getprop ro.build.version.sdk | tr -d '\r')"
# The package verifier of the Google APIs image is a suspect of the adb
# installs that never finish (API 24).
a shell settings put global verifier_verify_adb_installs 0 || true
a shell settings put global package_verifier_enable 0 || true
# flutter test installs the app with adb install, which streams the APK
# into cmd package install. On Android 7 (API 24 and 25) that stream
# stalls on some hosts: the install session starts (free_cache in the
# log), the APK never arrives, and the try waits to its end. Seen on the
# AWS runners from 24-11-2026, on half of the installs; the Azure ones
# install in 5 s. adb install --no-streaming pushes the APK and runs pm
# install instead, and emu-logs/flutter-adb-<api>.log lists those
# installs. flutter takes <sdk>/cmdline-tools/adb before
# platform-tools/adb (AndroidSdk.getPlatformToolsPath in flutter_tools),
# so an adb there that adds the flag reaches flutter's installs alone:
# the adb calls of this script are unchanged.
api_level=$(a shell getprop ro.build.version.sdk | tr -d '\r')
sdk_dir=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
if [ -n "$api_level" ] && [ "$api_level" -lt 26 ] && [ -n "$sdk_dir" ] &&
  [ -x "$sdk_dir/platform-tools/adb" ] && [ ! -e "$sdk_dir/cmdline-tools/adb" ]; then
  flutter_adb="$sdk_dir/cmdline-tools/adb"
  mkdir -p "$sdk_dir/cmdline-tools"
  cat > "$flutter_adb" <<EOF
#!/usr/bin/env bash
# From scripts/ci/android_emulator.sh: adb install without streaming.
args=()
added=0
for x in "\$@"; do
  args+=("\$x")
  if [ \$added = 0 ] && [ "\$x" = install ]; then args+=(--no-streaming); added=1; fi
done
[ \$added = 1 ] && echo "\$(date +%T) \${args[*]}" >> "$PWD/emu-logs/flutter-adb-$api.log"
exec "$sdk_dir/platform-tools/adb" "\${args[@]}"
EOF
  chmod +x "$flutter_adb"
  trap 'rm -f "$flutter_adb"' EXIT
  echo "flutter installs with adb install --no-streaming on API $api_level"
fi
a logcat -b all -c || true
# events carries the activity relaunches and configuration changes.
: > "emu-logs/logcat-$api.txt"
start_logcat
# A file that hangs prints nothing: once seen, the activity recreated under
# a running test (API 34: CONFIG_ASSETS_PATHS, a change of the app's asset
# paths after boot, which no configChanges can keep out) and adb install
# stuck before the app ran (API 24).
# Each file gets 8 minutes; one that times out dumps the device state, and
# runs once more when its tests had not started or their activity went. Its outcome is pass, fail or infra. fail: a test failed,
# or the file hung once its tests had started, unless Android had made the
# activity again under them (relaunched). infra: every try timed out
# before any test started (an install that never ended, an app that never
# attached), or the emulator went away before one did, which says nothing
# about the code. A try that ends before its tests start on a link found
# broken after it does not count: the file gets one more, three at most.
# Only fail fails the job. An infra file runs once more at the end, on a
# device booted again; still infra, it is a warning and a line of the
# summary, which the Summary job of devices.yml fails on.
dump() {
  local pid; pid=$(a shell pidof $app | tr -d '\r')
  { echo "== $1 at $(date +%T), pid ${pid:-none}"
    a shell pm path $app
    a shell dumpsys activity activities | grep -A4 "$app" | head -40
    [ -n "$pid" ] && a shell debuggerd -b "$pid"
    a shell dumpsys media.audio_flinger | head -80
  } > "emu-logs/hang-$1-$api.txt" 2>&1
}
# Whether the flutter test log $1 shows a test that started: a progress
# line past the loading of the file.
started() { grep -E '[0-9]+:[0-9]+ \+[0-9]+[^:]*: ' "$1" | grep -qv -e ': loading ' -e ': Some tests failed'; }
fails=0
infras=0
summary="emu-logs/summary-$api.txt"
: > "$summary"
infra_files=()
streak=0
repass=0
# The logs of the second pass: <name>-<api>-<try>-repass.log.
tag=''

outcome() { # file, pass | fail | infra | skip
  if [ $repass = 1 ]; then
    # The second pass of a file that never started: its line says both.
    if [ "$2" = infra ]; then
      echo "::warning::$1 never started on API $api, twice: infrastructure. Run it again before a release."
      return
    fi
    infras=$((infras - 1))
    python3 -I - "$summary" "$1" "$2" <<'PY'
import sys
path, name, result = sys.argv[1:]
lines = open(path).read().splitlines()
lines = [f'{name} {result} (infra, then re-pass)' if l == f'{name} infra' else l for l in lines]
open(path, 'w').write('\n'.join(lines) + '\n')
PY
    echo "$1 $2 (infra, then re-pass)"
    [ "$2" = fail ] && { fails=$((fails + 1)); echo "::error::$1 failed on API $api"; }
    return
  fi
  echo "$1 $2" | tee -a "$summary"
  case $2 in
    fail) fails=$((fails + 1)); streak=0; echo "::error::$1 failed on API $api" ;;
    infra)
      infras=$((infras + 1))
      infra_files+=("$1")
      streak=$((streak + 1))
      echo "::warning::$1 never started on API $api: a second pass runs it again at the end."
      # Two files in a row that never started: the device is stuck (an
      # install that never ends, seen on API 24 for every file after
      # one), and the next files would only spend their tries on it.
      if [ $streak -ge 2 ]; then
        reboot_device "two files in a row never started" || true
        streak=0
      fi
      ;;
    *) streak=0 ;;
  esac
}
# Whether the try that left log $1 says nothing about the code: none of
# its tests started, and the emulator went away or the link is broken.
link_lost() { ! started "$1" && { lost || ! link_ok; }; }
# A try in the background: flutter test of file $1 into log $2, its pid in
# ftpid. A try whose app never attaches ends at 4 minutes, not at the 8 of
# a try whose tests run: the app is up a second after its install, and
# flutter test finds it through logcat within seconds when the device
# works (the TV image's log once stalled and every file after waited 2x8
# minutes). An app that says its VM service listens and has no test
# running MAK_ATTACH_DEADLINE (60) s later was missed by flutter test, and
# ends there: in a try that works a whole file takes less (the Wear image
# once spent 16 minutes on four such tries). nostart says when a try ended
# in one of the two ways.
flutter_try() { # file, log
  local limit=480
  # Every case of every platform is in this one.
  [ "$1" = cases_test.dart ] && limit=1200
  timeout -s INT -k 30 $limit flutter test "integration_test/$1" -d emulator-5554 -r expanded "${defines[@]}" > "$2" 2>&1 &
  ftpid=$!
  ft0=$SECONDS
  nostart=0
  listening=''
  listened0=$(listened)
  capture0=$(capture_size)
}
# How many times the app said its VM service listens, in the capture.
listened() { grep -ac 'Dart VM service is listening' "emu-logs/logcat-$api.txt" 2> /dev/null || true; }
# Ends the try of log $1 when its time to start is over.
start_deadline() { # log
  local why=''
  if [ $nostart = 1 ] || started "$1"; then return; fi
  if [ -z "$listening" ] && [ "$(listened)" != "$listened0" ]; then listening=$SECONDS; fi
  if [ -n "$listening" ] && [ $((SECONDS - listening)) -ge "${MAK_ATTACH_DEADLINE:-60}" ]; then
    why="the app was up for ${MAK_ATTACH_DEADLINE:-60} s and flutter test never attached"
  elif [ $((SECONDS - ft0)) -ge "${MAK_START_DEADLINE:-240}" ]; then
    why="no test started in ${MAK_START_DEADLINE:-240} s"
  fi
  if [ -n "$why" ]; then
    echo "::warning::$why on API $api: ending the try"
    kill -INT "$ftpid" 2> /dev/null
    nostart=1
  fi
}
# Whether the app crashed since the try began: the am_crash event, which
# Android writes for a native crash too.
crashed() {
  tail -c "+$((capture0 + 1))" "emu-logs/logcat-$api.txt" 2> /dev/null | grep -aq "am_crash.*$app"
}
# Whether Android stopped the process of the app since the try began.
frozen() {
  tail -c "+$((capture0 + 1))" "emu-logs/logcat-$api.txt" 2> /dev/null | grep -aq "am_freeze.*$app"
}
# Whether Android made the activity of the app again since the try began
# for a change of its asset paths (CONFIG_ASSETS_PATHS, 80000000), the one
# change no configChanges can keep out: the test it takes with it hangs,
# whatever the code. Android 14 names the change in the last field of the
# event; without that field, as on Android 10 and before, any new activity
# counts.
relaunched() {
  tail -c "+$((capture0 + 1))" "emu-logs/logcat-$api.txt" 2> /dev/null |
    grep -aqE "[aw]m_relaunch(_resume)?_activity.*,$app/[^],]*(,80000000)?\]"
}
# The exit of a try, $2 as flutter test gave it: 124 when this script ended
# it, or when flutter test gave up on the app by itself before any test
# started. It gives the VM service 5 s to answer (integration_test_device
# of flutter_tools), or cannot start its Dart Development Service on it, and
# exits 1, as for a test that fails: both lost a complete check with the app
# up and listening (libmpv-scripts 51213240092 and 51332464759). The same when
# its adb logcat ends before the app speaks (52152285022), or adb loses an
# install and gives no reason (52784966168): when Android refuses the app it
# says INSTALL_..., and that is a failure. So is an app that crashed, whatever
# flutter test says of it.
exit_of() { # log, exit
  if [ "$2" != 0 ] && frozen; then
    echo "::warning::Android stopped the process of the app under this try on API $api" >&2
  fi
  if ! started "$1" && [ "$2" != 0 ] && crashed; then
    echo "::error::the app crashed before its tests started on API $api" >&2
    echo 1
    return
  fi
  if [ $nostart = 1 ]; then echo 124; return; fi
  if [ "$2" != 0 ] && ! started "$1" &&
    grep -qE -e 'Failed to load .*(Connecting to the VM Service timed out|Failed to start Dart Development Service)' \
      -e 'Error waiting for a debug connection: The log reader stopped unexpectedly' "$1"; then
    echo 124
    return
  fi
  if [ "$2" != 0 ] && ! started "$1" && grep -q 'adb: failed to install' "$1" &&
    ! grep -q 'INSTALL_' "$1"; then
    echo 124
    return
  fi
  echo "$2"
}
# The size of the capture of logcat: a try during which it did not grow
# had a device whose log stalled, and flutter test, which reads logcat to
# find the app, could not attach whatever the code.
capture_size() { cat "emu-logs/logcat-$api.txt" 2> /dev/null | wc -c | tr -d ' '; }
# Boots the emulator again, for a log that stalled or the second pass.
reboot_device() { # why
  echo "::warning::$1 on API $api: booting the emulator again"
  timeout 30 adb reboot > /dev/null 2>&1 || true
  sleep 10
  # A new boot: ready takes its boot_id, which lost() compares against.
  # adbd comes back unprivileged after a reboot: root again, for F278.
  mend && ready && { timeout 30 adb root > /dev/null 2>&1 || true; sleep 2; mend && ready; } || return 1
  freezer_off
  start_logcat
}
run() {
  local name=$1 try=0 spent=0 r log result='' hung=0 size0
  while [ $spent -lt 2 ] && [ $try -lt 3 ]; do
    try=$((try + 1))
    log="emu-logs/$name-$api-$try$tag.log"
    echo "== $name on API $api (try $try)"
    prepare "$name" || { echo "::warning::no adb link for $name on API $api"; spent=$((spent + 1)); continue; }
    size0=$(capture_size)
    flutter_try "$name" "$log"
    while kill -0 "$ftpid" 2> /dev/null; do start_deadline "$log"; sleep 2; done
    wait "$ftpid"
    r=$(exit_of "$log" $?)
    cat "$log"
    [ "$r" = 0 ] && { result=pass; break; }
    if link_lost "$log"; then recover "$name"; continue; fi
    # A log that did not grow over a try that never started: the device's
    # log stalled. It boots again, and the try does not count.
    if ! started "$log" && [ "$(capture_size)" = "$size0" ]; then
      reboot_device "the log stalled under $name" || true
      continue
    fi
    spent=$((spent + 1))
    if [ "$r" != 124 ] && [ "$r" != 137 ]; then result=fail; break; fi
    started "$log" && hung=1
    echo "::warning::$name timed out on API $api (try $try$([ $hung = 1 ] && echo ', tests running'))"
    dump "$name-$try"
    # A pass of the second try would hide a hang of the code.
    if [ $hung = 1 ] && ! relaunched; then result=fail; break; fi
  done
  if [ -z "$result" ]; then
    if [ $hung = 1 ]; then result=fail; else result=infra; fi
  fi
  outcome "$name" "$result"
}
run android_audiotrack_test.dart
run android_audiotrack_pause_test.dart
run android_outputs_test.dart
run android_owner_exit_test.dart
run android_engine_exit_test.dart
run media_session_test.dart
run android_focus_foreground_test.dart
# What doc/car.md promises, asked by an app of its own as a car asks it: the
# test app with lists (test_app/android/app/src/car, lib/car_entry.dart) is
# dead before each case, and the client (test_app/android/car) finds its
# service. flutter test cannot: its app has an activity, and goes at the end.
car=car_entry.dart
car_client=com.alesdrnz.mpv_audio_kit_test_car
car_case() { # case
  local said
  a shell am force-stop $app
  [ -z "$(a shell pidof $app | tr -d '\r')" ] || { echo "$app still runs"; return 1; }
  said=$(timeout 120 adb shell am instrument -r -w -e case "$1" $car_client/.Car)
  echo "$said"
  grep -q 'INSTRUMENTATION_CODE: -1' <<< "$said"
}
# Lets the client read the notifications, or not any more: who may is
# trusted by the kit as a car is, and only the real one has a car's name.
# An uninstall alone leaves the client trusted for a while (API 34).
car_listener() { # allow | disallow
  local listener=$car_client/$car_client.Listener
  if [ "$api_level" -ge 27 ]; then
    a shell cmd notification "$1_listener" $listener
  elif [ "$1" = allow ]; then
    a shell settings put secure enabled_notification_listeners $listener
  else
    a shell settings delete secure enabled_notification_listeners
  fi
}
car_cases() {
  car_listener disallow
  car_case stranger && car_case early-stranger || return 1
  car_listener allow
  car_case early && car_case follow && car_case choose && car_case resume || return 1
  # The client is gone, and the music goes on with no activity.
  a shell dumpsys activity services $app | grep -q 'isForeground=true' ||
    { echo "the service is not in the foreground"; return 1; }
  ! a shell dumpsys activity activities | grep "Hist .*$app/"
}
run_car() {
  local log="emu-logs/car-$api$tag.log" result=pass apk
  echo "== $car on API $api"
  flutter build apk --debug --target-platform android-x64 --android-project-arg=car=true \
    -t lib/$car > "$log" 2>&1 || result=fail
  for apk in build/app/outputs/flutter-apk/app-debug.apk build/car/outputs/apk/debug/car-debug.apk; do
    [ $result = pass ] || break
    { prepare $car && timeout 120 "${flutter_adb:-adb}" install -r "$apk"; } >> "$log" 2>&1 || result=infra
  done
  grep -q 'INSTALL_' "$log" && result=fail
  if [ $result = pass ] && ! car_cases >> "$log" 2>&1; then
    result=fail
    { lost || ! link_ok; } && result=infra
    a shell dumpsys media_session > "emu-logs/car-session-$api$tag.txt" 2>&1
  fi
  cat "$log"
  a uninstall $car_client > /dev/null 2>&1
  a uninstall $app > /dev/null 2>&1
  outcome $car $result
}
# A content provider, a media browser and an activity made again: the oldest
# Android and one of today.
if [ "$api" = 24 ] || [ "$api" = 34 ]; then
  run android_system_test.dart
  run_car
fi
# The cases of every platform, their file for the release gate below.
run cases_test.dart
# The player through the bundled libmpv: a file opens, plays and seeks, each
# codec decodes and TLS connects. One phone is enough: the binary is the
# same on every API.
if [ "$api" = 34 ]; then
  run smoke_test.dart
  run codec_coverage_test.dart
  run tls_handshake_test.dart
fi
# The media keys: the test prints "[key] KEYCODE_..." and waits for the
# player to follow. Two ways, each with the tries of run (the keys go out
# only once the test runs, so a try that never started sent none):
# input presses the key as a remote or a headset does, through the window
# in front first; dispatch hands it to the media sessions with `media
# dispatch`, as with another app in front.
run_keys() { # input | dispatch
  local via=$1 keys=android_remote_keys_test.dart try=0 spent=0 result=''
  while [ $spent -lt 2 ] && [ $try -lt 3 ]; do
    try=$((try + 1))
    echo "== $keys on API $api, keys by $via (try $try)"
    if ! prepare "$keys:$via"; then
      echo "::warning::no adb link for $keys:$via on API $api"
      spent=$((spent + 1))
      continue
    fi
    keys_try "$via" "$try"
    case $? in
      0) result=pass; break ;;
      2) recover "$keys:$via"; continue ;;
      3) spent=$((spent + 1)); result=fail; break ;;
    esac
    spent=$((spent + 1))
    dump "keys-$via-$try"
  done
  [ -z "$result" ] && result=infra
  outcome "$keys:$via" "$result"
}
# One try of the keys by $1, number $2: 0 pass, 1 timed out before the
# tests started, 2 a link lost before they started, 3 fail.
keys_try() { # input | dispatch, try
  local via=$1 keys=android_remote_keys_test.dart log pid sent=0 r key cues
  log="emu-logs/keys-$via-$api-$2$tag.log"
  flutter_try "$keys" "$log"
  pid=$ftpid
  while kill -0 $pid 2>/dev/null; do
    start_deadline "$log"
    mapfile -t cues < <(grep -o '\[key\] KEYCODE_[A-Z_]*' "$log")
    while [ $sent -lt ${#cues[@]} ]; do
      key=${cues[$sent]#\[key\] }
      echo "pressing $key by $via at $(date +%T)"
      if [ "$via" = input ]; then
        a shell input keyevent "$key"
      else
        # media dispatch names the keys without KEYCODE_MEDIA_, in lower
        # case and with dashes.
        k=${key#KEYCODE_MEDIA_}
        k=${k,,}
        # Android 11 and later: cmd media_session; the media tool up to 9.
        if [ "$sdk" -ge 30 ]; then
          a shell cmd media_session dispatch "${k//_/-}"
        else
          a shell media dispatch "${k//_/-}"
        fi
      fi
      sent=$((sent + 1))
      # Which session Android hands media keys to, and the state of each.
      a shell dumpsys media_session > "emu-logs/media-session-$via-$api-$2-$sent-$key.txt" 2>&1
    done
    sleep 0.2
  done
  wait $pid
  r=$(exit_of "$log" $?)
  cat "$log"
  if [ $r = 0 ]; then return 0; fi
  if link_lost "$log"; then return 2; fi
  if { [ $r = 124 ] || [ $r = 137 ]; } && ! started "$log"; then return 1; fi
  return 3
}
sdk=$(a shell getprop ro.build.version.sdk | tr -d '\r')
run_keys input
# Android 10 has no tool that reaches the sessions: its media tool hands
# them nothing, and cmd media_session came with 11.
if [ "$sdk" = 29 ]; then
  outcome "android_remote_keys_test.dart:dispatch" skip
else
  run_keys dispatch
fi
# Real calls (issue #32): the test prints "[host] <command>" and waits;
# this runs the commands in order. gsm call, accept and cancel go to the
# emulator console, and Telecom takes and gives back the audio focus as
# on a phone. noisy sends ACTION_AUDIO_BECOMING_NOISY as root: the image
# has no headset port for AudioService to unplug. An image without
# telephony (TV, Wear), or one that refuses root, skips the file.
calls=android_call_test.dart
run_calls() {
  local try=0 spent=0 result=''
  if ! a shell pm list features | grep -q 'feature:android.hardware.telephony$'; then
    outcome $calls skip
    return
  fi
  if [ "$(a shell id -un | tr -d '\r')" != root ]; then
    outcome $calls skip
    return
  fi
  # A call must show in the focus stack before the file runs: an image
  # whose calls take none would only time out.
  if ! call_takes_focus; then
    echo "::notice::a call takes no audio focus on API $api: $calls skipped"
    outcome $calls skip
    return
  fi
  while [ $spent -lt 2 ] && [ $try -lt 3 ]; do
    try=$((try + 1))
    echo "== $calls on API $api (try $try)"
    if ! prepare "$calls"; then
      echo "::warning::no adb link for $calls on API $api"
      spent=$((spent + 1))
      continue
    fi
    calls_try "$try"
    case $? in
      0) result=pass; break ;;
      2) recover "$calls"; continue ;;
      3) spent=$((spent + 1)); result=fail; break ;;
    esac
    spent=$((spent + 1))
    dump "calls-$try"
  done
  [ -z "$result" ] && result=infra
  # A call left ringing would hold the focus for every file after.
  a emu gsm cancel 5551234 > /dev/null 2>&1 || true
  outcome $calls "$result"
}
# Whether Telecom holds the audio focus for a call, as on a phone: in the
# focus stack, not in the log of past focus commands that follows it.
call_focus() {
  a shell dumpsys audio | sed -n '/Audio Focus stack entries/,/^$/p' |
    grep -q 'client: AudioFocus_For_Phone_Ring_And_Calls'
}
# Answers the call once Telecom has it. The modem lists the call as
# incoming at once, before Telecom sees it, and an accept sent then is
# lost: on the Wear image (Devices 46261842866) the call never took the
# focus. It is sent again each second until the focus shows, 10 s at most.
answer_call() {
  local n
  for n in $(seq 1 10); do
    sleep 1
    a emu gsm accept 5551234 > /dev/null 2>&1 || true
    call_focus && return 0
  done
  return 1
}
# Whether a call of the emulator console takes the audio focus.
call_takes_focus() {
  local found=0
  a emu gsm call 5551234 > /dev/null 2>&1 || return 1
  answer_call || found=1
  a emu gsm cancel 5551234 > /dev/null 2>&1 || true
  sleep 2
  return $found
}
# One try, number $1: 0 pass, 1 timed out before the tests started, 2 a
# link lost before they started, 3 fail.
calls_try() { # try
  local log pid sent=0 r cue cues
  log="emu-logs/calls-$api-$1$tag.log"
  flutter_try "$calls" "$log"
  pid=$ftpid
  while kill -0 $pid 2> /dev/null; do
    start_deadline "$log"
    mapfile -t cues < <(grep -oE '\[host\] (gsm (call|accept|cancel)|noisy)' "$log")
    while [ $sent -lt ${#cues[@]} ]; do
      cue=${cues[$sent]#\[host\] }
      echo "host: $cue at $(date +%T)"
      case $cue in
        'gsm call') a emu gsm call 5551234 ;;
        'gsm accept') answer_call || echo "::warning::the call never took the audio focus" ;;
        'gsm cancel') a emu gsm cancel 5551234 ;;
        noisy) a shell am broadcast -a android.media.AUDIO_BECOMING_NOISY \
          -p com.alesdrnz.mpv_audio_kit_test_app > /dev/null ;;
      esac
      sent=$((sent + 1))
      a shell dumpsys audio > "emu-logs/calls-audio-$api-$1-$sent.txt" 2>&1
    done
    sleep 0.2
  done
  wait $pid
  r=$(exit_of "$log" $?)
  cat "$log"
  if [ $r = 0 ]; then return 0; fi
  if link_lost "$log"; then return 2; fi
  if { [ $r = 124 ] || [ $r = 137 ]; } && ! started "$log"; then return 1; fi
  return 3
}
run_calls
# F278: the test waits for the kill. One try: the kill is part of it.
f278=android_audiotrack_dead_object_test.dart
run_f278() {
  local log pid r before after
  # Killing audioserver takes root, which a production image refuses (the TV
  # image of API 36): there the phones cover F278.
  if [ "$(a shell id -un | tr -d '\r')" != root ]; then
    outcome $f278 skip
    return
  fi
  log="emu-logs/dead-object-$api${1:+-$1}.log"
  echo "== $f278 on API $api"
  prepare $f278 || echo "::warning::no adb link for $f278 on API $api"
  flutter_try "$f278" "$log"
  pid=$ftpid
  for _ in $(seq 1 600); do
    grep -q '\[f278\] playing' "$log" && break
    kill -0 $pid 2>/dev/null || break
    start_deadline "$log"
    sleep 0.5
  done
  if grep -q '\[f278\] playing' "$log"; then
    before=$(a shell pidof audioserver | tr -d '\r')
    a shell kill -9 "$before" || a shell killall audioserver || true
    for _ in $(seq 1 20); do
      after=$(a shell pidof audioserver | tr -d '\r')
      [ -n "$after" ] && [ "$after" != "$before" ] && break
      sleep 0.5
    done
    echo "audioserver pid ${before:-none} then ${after:-none} at $(date +%T)"
    if [ -n "$before" ] && [ -n "$after" ] && [ "$after" != "$before" ]; then
      # The test waits for this file, not for a stop: Android's AudioTrack can
      # restore the track by itself, and then playback never stops.
      a shell run-as $app touch cache/f278_killed
    else
      echo "::warning::audioserver was not restarted on API $api"
    fi
  fi
  wait $pid
  r=$(exit_of "$log" $?)
  cat "$log"
  if [ $r = 0 ]; then
    outcome $f278 pass
  elif ! started "$log" && lost; then
    recover $f278
    outcome $f278 infra
  elif { [ $r = 124 ] || [ $r = 137 ]; } && ! started "$log"; then
    dump "$f278"
    outcome $f278 infra
  else
    outcome $f278 fail
  fi
}
run_f278
# The files that never started get one more pass, on a device booted
# again, so a stuck install or a lost link of the first pass does not reach
# the release as "run it again". Never a file that ran and failed: its
# result stands. The summary keeps both: "<file> pass (infra, then re-pass)"
# or the infra line as it was, which the Summary job of devices.yml fails on.
if [ ${#infra_files[@]} -gt 0 ]; then
  echo "== a second pass for ${#infra_files[@]} file(s) that never started on API $api"
  first=("${infra_files[@]}")
  infra_files=()
  if reboot_device "a second pass"; then
    repass=1
    tag=-repass
    for item in "${first[@]}"; do
      case $item in
        "$f278") run_f278 repass ;;
        android_remote_keys_test.dart:*) run_keys "${item#*:}" ;;
        "$calls") run_calls ;;
        "$car") run_car ;;
        *) run "$item" ;;
      esac
    done
    repass=0
  else
    echo "::warning::the emulator of API $api did not come back for the second pass"
  fi
fi
# cases-<platform>.json, in the directory of the app: the last try counts.
mapfile -t case_logs < <(ls -tr emu-logs/cases_test.dart-"$api"-*.log 2> /dev/null)
python3 "$here/case_report.py" "$platform" "${case_logs[@]:-none}" || fails=$((fails + 1))
{
  echo "### Android emulator API $api"
  echo
  echo "| file | outcome |"
  echo "|---|---|"
  while read -r file result; do echo "| $file | $result |"; done < "$summary"
  [ $infras -gt 0 ] && echo && echo "$infras file(s) never started, after a second pass: run them again before a release."
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
[ $fails = 0 ]
