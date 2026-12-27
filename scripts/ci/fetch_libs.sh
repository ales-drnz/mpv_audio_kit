#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# fetch_libs.sh <Build run id> <artifact> <directory> [repository]: the
# artifact of a libmpv-scripts Build. A download that fails or runs past
# MAK_FETCH_SECONDS (120) is made again from nothing, three tries in all. An
# artifact that is not there, or a file that is not the one of its
# manifest.json, is no accident of the network: red at once.
#
# The same file is in both repositories, .github/ci/fetch_libs.sh of
# libmpv-scripts and scripts/ci/fetch_libs.sh of mpv_audio_kit, and no
# workflow downloads a Build without it. It runs on Linux, macOS and
# Windows.
set -euo pipefail
run="$1" artifact="$2" dir="$3" repo="${4:-ales-drnz/libmpv-scripts}"

bounded() { # seconds, command...: macOS has no timeout
  if [[ -x /usr/bin/timeout ]]; then
    /usr/bin/timeout "$@"
  else
    perl -e 'alarm shift; exec @ARGV or die' "$@"
  fi
}
sha() {
  if command -v sha256sum > /dev/null; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -d' ' -f1
}

error="$(mktemp)"
trap 'rm -f "$error"' EXIT
for try in 1 2 3; do
  rm -rf "$dir"
  mkdir -p "$dir"
  if bounded "${MAK_FETCH_SECONDS:-120}" gh run download "$run" -R "$repo" -n "$artifact" -D "$dir" 2> "$error"; then
    break
  fi
  cat "$error" >&2
  if grep -qiE 'no (valid )?artifacts? (found|matches)|HTTP 404' "$error"; then
    echo "::error::Build $run of $repo has no artifact $artifact" >&2
    exit 1
  fi
  if [[ "$try" == 3 ]]; then
    echo "::error::$artifact of Build $run did not download in three tries" >&2
    exit 1
  fi
  echo "::warning::$artifact of Build $run did not download (try $try of 3)" >&2
  sleep $((try * ${MAK_FETCH_PAUSE:-10}))
done
echo "$artifact of Build $run: downloaded in $dir"
[[ -f "$dir/manifest.json" ]] || exit 0
# jq.exe on Windows ends its lines with CRLF.
jq -r '.assets | to_entries[] | "\(.value) \(.key)"' "$dir/manifest.json" | tr -d '\r' |
  while read -r want name; do
    if [[ ! -f "$dir/$name" || "$(sha "$dir/$name")" != "$want" ]]; then
      echo "::error::$name of Build $run is not the one of its manifest" >&2
      exit 1
    fi
    echo "$name OK"
  done
