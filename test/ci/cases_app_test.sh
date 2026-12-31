#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# scripts/ci/cases_app.sh on an app written here.
#
#   bash test/ci/cases_app_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

app="$scratch/app"
mkdir -p "$app/lib" "$app/test"
printf 'name: app\n\ndependencies:\n  flutter:\n    sdk: flutter\n\nflutter:\n  uses-material-design: true\n' > "$app/pubspec.yaml"
bash "$repo_root/scripts/ci/cases_app.sh" "$app" webos-armv7l "$repo_root/test/fixtures/sine_5s.flac"
expect_eq "the platform is the app's" 1 "$(grep -c "casesApp('webos-armv7l')" "$app/lib/main.dart")"
expect_eq "the test of flutter create is gone" no "$([[ -e "$app/test" ]] && echo yes || echo no)"
expect_eq "the file it plays" yes "$(cmp -s "$app/assets/fixtures/play.flac" "$repo_root/test/fixtures/sine_5s.flac" && echo yes)"
expect_eq "the pubspec" "name: app

dependencies:
  mpv_audio_kit:
    path: $repo_root
  flutter:
    sdk: flutter

flutter:
  assets:
    - assets/fixtures/
    - assets/fixtures/codec/
  uses-material-design: true" "$(cat "$app/pubspec.yaml")"
# No file of the app imports one that is not in it, or a package it lacks.
missing="$(cd "$app/lib/cases" && grep -hoE "^import '[^']*'" *.dart | cut -d"'" -f2 | sort -u |
  while read -r f; do
    case "$f" in dart:* | package:flutter/* | package:mpv_audio_kit/mpv_audio_kit.dart) ;; *) [[ -f "$f" ]] || echo "$f" ;; esac
  done)"
expect_eq "every import is there" "" "$missing"
got=0
echo 'name: app' > "$app/pubspec.yaml"
bash "$repo_root/scripts/ci/cases_app.sh" "$app" webos-armv7l "$repo_root/test/fixtures/sine_5s.flac" 2> /dev/null || got=$?
expect_eq "another pubspec is refused" 1 "$got"

finish
