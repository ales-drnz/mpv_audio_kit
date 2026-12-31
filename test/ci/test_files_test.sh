#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Every test file runs somewhere. Under test/, Test (Linux) runs all that Linux
# can, Test (macOS) and Test (Windows) the files of platform_tests.sh, and Test
# (Web) the ones of test/web. In test_app, the simulator runs all that is not
# of one system (devices.yml), and the ones of a system are named by its job.
# The skips that are listed name files and cases that are there.
#
#   bash test/ci/test_files_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

# The files of <root>/test no job runs.
nowhere() { # root
  local f on
  (cd "$1" && find test -name '*_test.dart' | sort) | while read -r f; do
    on="$(sed -n "s/^@TestOn('\(.*\)').*/\1/p" "$1/$f")"
    case "$on" in
      '' | *linux* | vm) ;;
      browser) [[ "$f" == test/web/* ]] || echo "$f" ;;
      *mac-os* | *windows*) grep -qx "$f" <(bash "$repo_root/scripts/ci/platform_tests.sh" "$1") || echo "$f" ;;
      *) echo "$f" ;;
    esac
  done
}
# The files of <root>/test_app/integration_test no job runs.
app_nowhere() { # root
  local f where
  (cd "$1/test_app/integration_test" && ls ./*_test.dart) | while read -r f; do
    f="$(basename "$f" .dart)"
    case "$f" in
      android_*) where=scripts/ci/android_emulator.sh ;;
      linux_* | windows_*) where=.github/workflows/ci.yml ;;
      *) continue ;;
    esac
    grep -qw "$f" "$1/$where" || echo "$f"
  done
}
# The rows of expected_skips.tsv whose file is not in <root>/test, and whose
# case is not in the list.
stale() { # root
  local ids platform what name why
  ids="$(sed -n "s/.*Case( *'\(C[0-9a-z]*\)'.*/\1/p; s/^ *'\(C[0-9]*[a-z]*\)',\$/\1/p; s/.*_gone( *'\(C[0-9a-z]*\)'.*/\1/p" \
    "$1"/test_app/integration_test/_helpers/cases/*_cases.dart)"
  grep -v '^#' "$1/test/expected_skips.tsv" | while IFS=$'\t' read -r platform what name why; do
    [[ -n "$platform$name$why" ]] || continue
    case "$what" in
      *.*) [[ -f "$1/test/$what" ]] || echo "$what" ;;
      *) grep -qx "$what" <<< "$ids" || echo "$what" ;;
    esac
  done
}

x="$scratch/x"
cases="$x/test_app/integration_test/_helpers/cases"
mkdir -p "$x"/test/{unit,web} "$cases" "$x"/{scripts/ci,.github/workflows}
echo "@TestOn('browser')" | tee "$x/test/unit/a_test.dart" > "$x/test/web/b_test.dart"
echo "@TestOn('mac-os')" > "$x/test/unit/c_test.dart"
echo "@TestOn('ios')" > "$x/test/unit/d_test.dart"
expect_eq "a file of no job is found" "test/unit/a_test.dart test/unit/d_test.dart" "$(nowhere "$x" | xargs)"
touch "$x"/test_app/integration_test/{android_a,android_b,linux_a,smoke}_test.dart
echo 'run android_a_test.dart' > "$x/scripts/ci/android_emulator.sh"
echo 'for f in linux_a_test; do' > "$x/.github/workflows/ci.yml"
expect_eq "one of the app too" android_b_test "$(app_nowhere "$x" | xargs)"
echo "  Case('C1', 'a', run)," > "$cases/a_cases.dart"
printf 'p\tC1\t*\tw\np\tC7\t*\tw\np\tunit/a_test.dart\t*\tw\np\tunit/z_test.dart\t*\tw\n' > "$x/test/expected_skips.tsv"
expect_eq "a skip of what is gone is found" "C7 unit/z_test.dart" "$(stale "$x" | xargs)"

expect_eq "every file of test/ runs somewhere" "" "$(nowhere "$repo_root")"
expect_eq "every file of the app too" "" "$(app_nowhere "$repo_root")"
expect_eq "each skip names something" "" "$(stale "$repo_root")"
finish
