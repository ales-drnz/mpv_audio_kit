#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Writes the lavfi stage of every typed effect corner and sample to <file>,
# the input of the AddressSanitizer sweep of libmpv-scripts:
#
#   tool/asan/af_corners.sh /tmp/corners.tsv
#   bash ../libmpv-scripts/verify/tests/filter_bounds_test.sh \
#     --sweep /tmp/corners.tsv /tmp/sweep
#
# The sweep builds the FFmpeg of the libmpv release with every filter the
# kit uses, under AddressSanitizer, and runs each stage on its own on two
# seconds of a stereo tone, to the end of the stream. A stage that reads or
# writes out of its buffers fails with the report. After a codegen or an
# FFmpeg bump, run both.
set -euo pipefail

out="${1:?usage: tool/asan/af_corners.sh <file>}"
out="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
cd "$(dirname "$0")/../.."
MAK_AF_CORNERS_OUT="$out" flutter test --reporter expanded tool/asan/af_corners_test.dart
