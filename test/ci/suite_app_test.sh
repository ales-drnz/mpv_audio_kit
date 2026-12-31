#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# scripts/ci/suite_app.py on a kit written here, and on this one: every test
# file runs in the app or has its reason in test/suite/files.tsv.
#
#   bash test/ci/suite_app_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

kit="$scratch/kit" app="$scratch/app"
mkdir -p "$kit"/{scripts/ci,test/{suite,runtime/a,_helpers,fixtures/codec,web}} "$app/lib"
cp "$repo_root"/scripts/ci/{case_report,suite_app}.py "$kit/scripts/ci/"
touch "$kit"/test/{fixtures/codec/a.mp3,web/parity_trace.txt,_helpers/h.dart,runtime/a/one_test.dart}
printf "@TestOn('mac-os || linux || windows')\n@Timeout(Duration(minutes: 2))\nlibrary;\n" > "$kit/test/runtime/a/two_test.dart"
echo "@TestOn('mac-os')" > "$kit/test/runtime/a/mac_test.dart"
printf 'dev_dependencies:\n  test: ^1.25.0\n  test_api: ^0.7.8\n' > "$kit/pubspec.yaml"
pubspec='name: app\n\ndev_dependencies:\n  test: any\n\nflutter:\n  assets:\n    - assets/fixtures/\n'
printf "$pubspec" > "$app/pubspec.yaml"
mac='*\truntime/a/mac_test.dart\tout\ta device of the host\n'
make() { # rows of files.tsv, argument...
  printf "$1" > "$kit/test/suite/files.tsv"
  shift
  python3 "$kit/scripts/ci/suite_app.py" "$app" tizen-x86_64 "$@" > "$scratch/out" 2>&1
}
files() { sed -n "s|^  SuiteFile('test/runtime/a/\(.*\)_test.dart', t[0-9]*\.main\(.*\)),\$|\1\2|p" "$app/lib/suite/main.dart" | paste -sd ' ' -; }
refused() { # name, message, rows, argument...
  local name=$1 message=$2 got=0
  shift 2
  make "$@" || got=$?
  expect_eq "$name" "1 1" "$got $(grep -c -- "$message" "$scratch/out")"
}

make "$mac"
expect_eq "a file runs without being named" \
  "one two, timeout: Timeout(Duration(minutes: 2))" "$(files)"
expect_eq "the fixtures are assets" yes "$([[ -f "$app/assets/suite/test/fixtures/codec/a.mp3" ]] && echo yes)"
make "$mac"
expect_eq "the pubspec, also the second time" "name: app

dev_dependencies:
  test_api: ^0.7.8
  test: any

flutter:
  assets:
    - assets/suite/test/fixtures/codec/
    - assets/suite/test/web/
    - assets/fixtures/" "$(cat "$app/pubspec.yaml")"
make "$mac"'tizen-x86_64\truntime/a/one_test.dart\talone\tit is the first\n'
expect_eq "one that runs alone" 1 "$(files | grep -c 'one, alone: true')"
make "$mac"'tizen-x86_64\truntime/a/two_test.dart\tout\tno\nios-sim\truntime/a/one_test.dart\tout\tno\n'
expect_eq "the rows of the platform count" one "$(files)"
make "$mac" runtime/a/two_test.dart runtime/a/one_test.dart
expect_eq "the files that are named, in that order" "two, timeout: Timeout(Duration(minutes: 2)) one" "$(files)"

refused "a file of one system needs a row" 'mac_test.dart runs on mac-os alone' ''
refused "for every platform" 'mac_test.dart runs on mac-os alone' 'ios-sim\truntime/a/mac_test.dart\tout\twhy\n'
refused "a row needs a reason" 'has not 4 columns' '*\truntime/a/mac_test.dart\tout\t\n'
refused "and a file" 'names runtime/a/gone_test.dart' "$mac"'*\truntime/a/gone_test.dart\tout\twhy\n'
refused "and a word that is known" 'says "never"' "$mac"'*\truntime/a/one_test.dart\tnever\twhy\n'
refused "a file that is out cannot be named" "not in the suite of tizen-x86_64" "$mac" runtime/a/mac_test.dart

# This kit, in a copy of test_app.
real="$scratch/real"
got=0
python3 "$repo_root/scripts/ci/suite_app.py" "$real" macos-arm64 || got=$?
expect_eq "every file of the suite runs or has its row" 0 "$got"
expect_eq "the app has the kit" 1 "$(grep -c "path: $repo_root\$" "$real/pubspec.yaml")"
# The probe of the build hook is a program of its own, which no test imports.
missing="$(cd "$real/lib/suite" && grep -roE --exclude=hook_release_probe.dart "^(import|export|part) '[^:']*'" . | tr -d "'" | sort -u |
  while IFS=': ' read -r file _ to; do [[ -f "$(dirname "$file")/$to" ]] || echo "$file: $to"; done)"
expect_eq "every import is there" "" "$missing"
packages="$(cd "$real/lib/suite" && grep -rhoE "^import 'package:[a-z_]+" . | cut -d: -f2 | sort -u |
  while read -r p; do grep -q "^  $p:" "$real/pubspec.yaml" || echo "$p"; done)"
expect_eq "and every package" "" "$packages"

finish
