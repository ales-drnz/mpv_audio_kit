#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Prints the test files whose result can depend on the host, one per line:
# the ones under test/runtime, test/media_session and test/packaging, and
# elsewhere the ones that import dart:io, dart:ffi or package:ffi, carry
# @TestOn, reach libmpv through the test helpers, or start a dart process.
# The rest is Dart alone, and gives on macOS what it gives on Linux, which
# runs the whole suite.
# Test (macOS) in ci.yml runs only these.
#
# --alone prints the ones of them that hold a test tagged alone
# (dart_test.yaml), for the step that runs those by themselves: with -t alone
# package:test would load every file to look for the tag.
#
#   scripts/ci/platform_tests.sh [--alone] [repository root]
set -euo pipefail

only=''
if [[ "${1:-}" == --alone ]]; then
  only="'alone'"
  shift
fi

cd "${1:-$(dirname "$0")/../..}"

# What reaches libmpv or the host from a test file.
marks="^import 'dart:(io|ffi)'|^import 'package:ffi/|^@TestOn"
marks+="|runtimeSuite|libmpvReleaseGroup|needsLibmpvRelease|skipMissing"
marks+="|libmpvSkipReason|resolveLibmpv|slowCoreShimSuite|buildPlayer"
marks+="|MpvAudioKit\.ensureInitialized|(^|[^A-Za-z0-9_])Player\("
marks+="|runOutsidePackage|withPackageDartLock|runDartProbe"

find test -name '*_test.dart' | LC_ALL=C sort | while read -r f; do
  case "$f" in
    test/runtime/* | test/media_session/* | test/packaging/*)
      echo "$f"
      ;;
    *)
      if grep -qE "$marks" "$f"; then echo "$f"; fi
      ;;
  esac
done | while read -r f; do
  if [[ -z "$only" ]] || grep -qF "$only" "$f"; then echo "$f"; fi
done
