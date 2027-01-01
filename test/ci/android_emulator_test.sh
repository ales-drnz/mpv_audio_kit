#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# scripts/ci/android_emulator.sh against a fake adb and a fake flutter: a
# try whose app never attached is made again, a test that ran and failed is
# not.
#
#   bash test/ci/android_emulator_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
script="${MAK_EMULATOR_SCRIPT:-$repo_root/scripts/ci/android_emulator.sh}"

bin="$scratch/bin"
mkdir -p "$bin"
real_sleep="$(command -v sleep)"
# The pauses of the script, short: the deadlines count real seconds.
cat > "$bin/sleep" <<SH
#!/usr/bin/env bash
exec "$real_sleep" 0.05
SH
# A device of API 34 that answers, whose shell is not root and which has no
# telephony: the files of a call and of audioserver are skipped.
cat > "$bin/adb" <<SH
#!/usr/bin/env bash
echo "\$*" >> "\$FAKE/adb"
case "\$*" in
  get-state) echo device ;;
  'shell echo ok') echo ok ;;
  'shell getprop sys.boot_completed') echo 1 ;;
  'shell getprop ro.build.version.sdk') echo 34 ;;
  'shell cat /proc/sys/kernel/random/boot_id') echo boot ;;
  'shell id -un') echo shell ;;
  'shell am instrument'*) echo "INSTRUMENTATION_CODE: \${CAR:--1}" ;;
  'shell dumpsys activity services'*) echo isForeground=true ;;
  'logcat -b main'*) exec "$real_sleep" 20 ;;
esac
SH
# What each try of a file does, one word per try in \$FAKE/<file>, pass
# without it.
cat > "$bin/flutter" <<SH
#!/usr/bin/env bash
name=\$(basename "\$2")
echo "\$name" >> "\$FAKE/tries"
n=\$(grep -cx "\$name" "\$FAKE/tries")
what=\$(sed -n "\${n}p" "\$FAKE/\$name" 2> /dev/null)
# The part of the capture this app writes.
echo 'I/flutter ( 1): The Dart VM service is listening on http://127.0.0.1:1/' >> emu-logs/logcat-34.txt
echo "00:00 +0: loading \$2"
[ "\$name" = cases_test.dart ] && echo "MAK_CASES C1" &&
  echo "MAK_CASE {\"id\":\"C1\",\"name\":\"n\",\"result\":\"\${CASE:-pass}\",\"why\":\"\",\"ms\":1}"
case \${what:-pass} in
  pass) echo '00:00 +0: a test'; echo '00:01 +1: All tests passed!' ;;
  fail) echo '00:00 +0: a test'; echo '00:01 +0 -1: a test [E]'; echo '00:01 +0 -1: Some tests failed.'; exit 1 ;;
  failed-late)
    echo '00:00 +0: a test'
    echo '  Failed to load "x": Connecting to the VM Service timed out.'
    exit 1 ;;
  hung | hung-relaunch | hung-rotated | hung-old)
    echo '00:00 +0: a test'
    case \$what in
      hung-relaunch) echo 'I/wm_relaunch_resume_activity( 9): [0,1,7,com.alesdrnz.mpv_audio_kit_test_app/.MainActivity,80000000]' ;;
      hung-rotated) echo 'I/wm_relaunch_resume_activity( 9): [0,1,7,com.alesdrnz.mpv_audio_kit_test_app/.MainActivity,480]' ;;
      hung-old) echo 'I/am_relaunch_resume_activity( 9): [0,1,7,com.alesdrnz.mpv_audio_kit_test_app/.MainActivity]' ;;
    esac >> emu-logs/logcat-34.txt
    exit 124 ;;
  vm-timeout)
    echo "00:00 +0 -1: loading \$2 [E]"
    echo "  Failed to load \"\$2\": Connecting to the VM Service timed out."
    echo '00:00 +0 -1: Some tests failed.'; exit 1 ;;
  no-log | crash-log)
    [ "\$what" = crash-log ] &&
      echo 'I/am_crash( 9): [1,0,com.alesdrnz.mpv_audio_kit_test_app,0,Native crash,Segmentation fault]' >> emu-logs/logcat-34.txt
    echo 'Error waiting for a debug connection: The log reader stopped unexpectedly'
    echo "  Failed to load \"\$2\": Unable to start the app on the device."
    echo '00:00 +0 -1: Some tests failed.'; exit 1 ;;
  no-install | refused)
    echo "00:00 +0 -1: loading \$2 [E]"
    echo 'Error: ADB exited with exit code 1'
    [ "\$what" = refused ] && echo 'adb: failed to install app-debug.apk: Failure [INSTALL_FAILED_NO_MATCHING_ABIS]' ||
      echo 'adb: failed to install app-debug.apk: '
    echo "  Failed to load \"\$2\": Unable to start the app on the device."
    echo '00:00 +0 -1: Some tests failed.'; exit 1 ;;
  no-dds | crash)
    [ "\$what" = crash ] &&
      echo 'I/am_crash( 9): [1,0,com.alesdrnz.mpv_audio_kit_test_app,0,Native crash,Segmentation fault]' >> emu-logs/logcat-34.txt
    echo "00:00 +0 -1: loading \$2 [E]"
    echo "  Failed to load \"\$2\": Failed to start Dart Development Service"
    echo '00:00 +0 -1: Some tests failed.'; exit 1 ;;
  frozen)
    echo '00:00 +0: a test'
    echo 'I/am_freeze( 9): [1,com.alesdrnz.mpv_audio_kit_test_app]' >> emu-logs/logcat-34.txt
    exit 124 ;;
  no-build)
    echo "00:00 +0 -1: loading \$2 [E]"
    echo "  Failed to load \"\$2\": the build failed."
    echo '00:00 +0 -1: Some tests failed.'; exit 1 ;;
  never-attached) trap 'exit 1' INT; for _ in \$(seq 200); do "$real_sleep" 0.1; done ;;
esac
SH
chmod +x "$bin"/*

# Runs the script on the tries given as file=word,word.
emulator() {
  local spec
  FAKE="$(mktemp -d -p "$scratch")"
  export FAKE
  : > "$FAKE/tries"
  for spec in "$@"; do tr , '\n' <<< "${spec#*=}" > "$FAKE/${spec%%=*}"; done
  mkdir "$FAKE/app"
  exit=0
  (cd "$FAKE/app" && env -u ANDROID_HOME -u ANDROID_SDK_ROOT -u GITHUB_STEP_SUMMARY \
    PATH="$bin:$PATH" MAK_LIBMPV_RELEASE=31 MAK_ATTACH_DEADLINE=2 MAK_START_DEADLINE=8 \
    bash "$script" 34 > "$FAKE/log" 2>&1) || exit=$?
  summary="$FAKE/app/emu-logs/summary-34.txt"
}
line() { grep -F "$1 " "$summary" | sed "s/^$1 //"; }
tries() { grep -cx "$1" "$FAKE/tries" || true; }

t=media_session_test.dart
k=android_remote_keys_test.dart

emulator
expect_eq 'API 34 runs the playback files' 'pass pass pass' \
  "$(line smoke_test.dart) $(line codec_coverage_test.dart) $(line tls_handshake_test.dart)"

report="$FAKE/app/cases-android-api34.json"
expect_eq 'the cases leave their file' 1 "$(grep -c '"result": "pass"' "$report")"
expect_eq 'and the job is green' 0 "$exit"
CASE=skip emulator
expect_eq 'a case that skipped, which nobody expected, is red' 1 "$exit"

expect_eq 'the car passes' pass "$(line car_entry.dart)"
CAR=0 emulator
expect_eq 'a case of the car that failed is red' 'fail 1' "$(line car_entry.dart) $exit"

emulator "$t=vm-timeout,pass"
expect_eq 'flutter gave up on the app: tried again' pass "$(line $t)"
expect_eq 'two tries' 2 "$(tries $t)"
expect_eq 'the job is green' 0 "$exit"

emulator "$t=no-dds,pass"
expect_eq 'flutter could not start its service: tried again' 'pass 2' "$(line $t) $(tries $t)"
expect_eq 'the job is green too' 0 "$exit"

emulator "$t=no-log,pass"
expect_eq 'a try whose log reader stopped is made again' 'pass 2' "$(line $t) $(tries $t)"
emulator "$t=no-install,pass"
expect_eq 'an install that adb lost, without a reason, is made again' 'pass 2' "$(line $t) $(tries $t)"
emulator "$t=refused,pass"
expect_eq 'an app that Android refuses is a failure' 'fail 1' "$(line $t) $(tries $t)"
emulator "$t=crash-log,pass"
expect_eq 'an app that crashed under a stopped log reader is a failure' 'fail 1' "$(line $t) $(tries $t)"
emulator "$t=crash,pass"
expect_eq 'an app that crashed is a failure, not tried again' 'fail 1' "$(line $t) $(tries $t)"
expect_eq 'the job is red for it' 1 "$exit"

emulator "$t=pass" android_owner_exit_test.dart=crash
expect_eq 'the crash of one file is not of the next' pass "$(line $t)"

emulator "$k=vm-timeout,pass"
expect_eq 'the keys: tried again too' pass "$(line "$k:input")"
expect_eq 'the job of the keys is green' 0 "$exit"

emulator "$t=fail,pass"
expect_eq 'a test that failed stays a failure' fail "$(line $t)"
expect_eq 'one try' 1 "$(tries $t)"
expect_eq 'the job is red' 1 "$exit"

emulator "$t=failed-late,pass"
expect_eq 'the message after a test started is a failure' fail "$(line $t)"

emulator "$t=no-build,pass"
expect_eq 'a file that does not load for another reason is a failure' fail "$(line $t)"

emulator "$t=hung,pass"
expect_eq 'a file that hung once its tests ran is a failure' 'fail 1 1' "$(line $t) $(tries $t) $exit"

emulator "$t=hung-relaunch,pass"
expect_eq 'Android made the activity again under it: tried again' 'pass 2 0' "$(line $t) $(tries $t) $exit"

emulator "$t=hung-old,pass"
expect_eq 'the event of Android 9, without its cause: tried again' 'pass 2' "$(line $t) $(tries $t)"

emulator "$t=hung-rotated,pass"
expect_eq 'an activity made again for another cause is a failure' 'fail 1' "$(line $t) $(tries $t)"

emulator android_owner_exit_test.dart=hung-relaunch,pass "$t=hung,pass"
expect_eq 'the activity made again in one file is not of the next' 'pass fail' \
  "$(line android_owner_exit_test.dart) $(line $t)"

emulator "$t=hung-relaunch,hung-relaunch"
expect_eq 'hung twice is a failure' 'fail 2' "$(line $t) $(tries $t)"

emulator "$t=frozen,pass"
expect_eq 'a file whose app Android stopped is a failure' 'fail 1' "$(line $t) $(tries $t)"
expect_eq 'and the log says it was stopped' 1 \
  "$(grep -c 'Android stopped the process of the app under this try on API 34' "$FAKE/log")"
expect_eq 'the setting that keeps Android from it is made' 1 \
  "$(grep -cxF 'shell settings put global cached_apps_freezer disabled' "$FAKE/adb")"

start=$SECONDS
emulator "$t=never-attached,pass"
expect_eq 'the app was up and never attached: tried again' pass "$(line $t)"
expect_eq 'before the 8 s of a try that never starts' 1 "$((SECONDS - start < 8))"

emulator "$t=vm-timeout,vm-timeout,pass"
expect_eq 'two tries spent: the second pass' 'pass (infra, then re-pass)' "$(line $t)"

emulator "$t=vm-timeout,vm-timeout,vm-timeout,vm-timeout"
expect_eq 'never started: infra, which no Summary takes for green' infra "$(line $t)"

finish
