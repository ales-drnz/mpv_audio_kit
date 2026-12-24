#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Starts a release build of test_app/lib/release_entry.dart and reads its
# verdict: the app has two minutes to say MAK_RELEASE PASS.
#
#   scripts/ci/release_app.sh desktop <the program>
#   scripts/ci/release_app.sh android <the APK>     on the device adb sees
set -uo pipefail

[[ $# == 2 && -e "$2" ]] || { echo "usage: $0 desktop|android <program or APK>, which is there" >&2; exit 2; }
log="$(mktemp)"
said="$(mktemp)"
trap 'rm -f "$log" "$said"' EXIT

case "$1" in
  desktop)
    # The Windows app has no standard output: its first argument is the file
    # for the verdict.
    file="$said"
    command -v cygpath > /dev/null && file="$(cygpath -w "$said")"
    "$2" "$file" > "$log" 2>&1 &
    app=$!
    for _ in $(seq 120); do
      kill -0 "$app" 2> /dev/null || break
      sleep 1
    done
    if kill -0 "$app" 2> /dev/null; then
      kill -9 "$app"
      echo "::error title=Release app::no end in two minutes"
    fi
    wait "$app" 2> /dev/null
    code=$?
    cat "$said" >> "$log"
    ;;
  android)
    aapt="$(find "$ANDROID_HOME/build-tools" -name aapt2 | sort -V | tail -n 1)"
    package="$("$aapt" dump packagename "$2")"
    [[ -n "$package" ]] || { echo "::error title=Release app::no package name in $2"; exit 1; }
    timeout 300 adb install -r "$2" || exit 1
    adb logcat -c || true
    adb shell monkey -p "$package" -c android.intent.category.LAUNCHER 1 > /dev/null
    for _ in $(seq 60); do
      adb logcat -d > "$log" 2>&1
      grep -qE 'MAK_RELEASE (PASS|FAIL)|FATAL EXCEPTION|Fatal signal' "$log" && break
      sleep 2
    done
    code=0
    ;;
  *) echo "usage: $0 desktop|android <program or APK>" >&2; exit 2 ;;
esac

if [[ $code == 0 ]] && grep -q 'MAK_RELEASE PASS' "$log" &&
   ! grep -qE 'MAK_RELEASE FAIL|FATAL EXCEPTION' "$log"; then
  echo "MAK_RELEASE PASS"
  exit 0
fi
grep -E 'MAK_RELEASE|FATAL|Fatal signal|flutter|mpv' "$log" | tail -n 40
echo "::error title=Release app::exit code $code, $(grep -o 'MAK_RELEASE.*' "$log" | tail -n 1 || true)"
exit 1
