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
# --shard I/N prints every N-th file from the I-th (0 to N-1) of the sorted
# list: the shards share no file and together give the whole list. Test
# (macOS) runs two, as two jobs: its runner has 3 cores, where package:test
# runs one file at a time.
#
#   scripts/ci/platform_tests.sh [--shard I/N] [repository root]
set -euo pipefail

shard=0 shards=1
if [[ "${1:-}" == --shard ]]; then
  if ! [[ "${2:-}" =~ ^([0-9]+)/([1-9][0-9]*)$ ]] ||
    ((BASH_REMATCH[1] >= BASH_REMATCH[2])); then
    echo "platform_tests.sh: --shard wants I/N with I below N, not '${2:-}'" >&2
    exit 2
  fi
  shard="${BASH_REMATCH[1]}" shards="${BASH_REMATCH[2]}"
  shift 2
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
done | awk -v i="$shard" -v n="$shards" '(NR - 1) % n == i'
