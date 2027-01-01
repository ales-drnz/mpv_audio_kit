#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Tests scripts/ci/preflight.sh on copies of the real hook/build.dart and
# lib/src/internals/library/libmpv_release.dart, pinned to libmpv-r99, with the
# fake gh of test/ci/bin serving the release and the libmpv-scripts runs.
#
#   bash test/ci/preflight_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
preflight="$repo_root/scripts/ci/preflight.sh"

mkdir -p "$scratch/kit/hook" "$scratch/kit/lib/src/internals/library" "$scratch/kit/webos" "$scratch/kit/tvos"
cd "$scratch/kit"
cp "$repo_root/hook/build.dart" hook/build.dart
sed 's/^set(MAK_LIBMPV_RELEASE "[^"]*")$/set(MAK_LIBMPV_RELEASE "libmpv-r99")/' \
  "$repo_root/webos/CMakeLists.txt" > webos/CMakeLists.txt
grep -q '^set(MAK_LIBMPV_RELEASE "libmpv-r99")$' webos/CMakeLists.txt
sed 's/^let release = "[^"]*"$/let release = "libmpv-r99"/' \
  "$repo_root/tvos/Package.swift" > tvos/Package.swift
grep -q '^let release = "libmpv-r99"$' tvos/Package.swift
sed "s/^const String libmpvRelease = '[^']*';/const String libmpvRelease = 'r99';/" \
  "$repo_root/lib/src/internals/library/libmpv_release.dart" \
  > lib/src/internals/library/libmpv_release.dart
grep -q "^const String libmpvRelease = 'r99';" lib/src/internals/library/libmpv_release.dart
mapfile -t assets < <(grep -oE "^  'libmpv_[^']+':" hook/build.dart | tr -d "':" | tr -d ' ')
(( ${#assets[@]} >= 9 ))
# And the two pinned outside the hook, by the files that bundle them.
assets+=(libmpv_webos-armv7l.so libmpv_tvos.xcframework.zip)

# The release libmpv-r99 with these assets.
release() {
  printf '%s\n' "$@" | jq -R '{name: .}' | jq -s '{tag_name: "libmpv-r99", assets: .}' \
    > "$FAKE_GH/release/libmpv-r99.json"
}

# Runs the preflight as the changes job does and prints its exit status.
preflight() { # run, token, fork
  local status=0
  LIBMPV_SCRIPTS_RUN="$1" LIBMPV_SCRIPTS_TOKEN="$2" FORK="$3" GH_TOKEN=workflow-token \
    "$preflight" > "$FAKE_GH/log" 2>&1 || status=$?
  echo "$status"
}

new_gh
release "${assets[@]}"
expect_eq "a published release passes" 0 "$(preflight "" "" "")"
expect_eq "looked up with the workflow token on the hook's repository" \
  "workflow-token api repos/ales-drnz/mpv_audio_kit/releases/tags/libmpv-r99 --jq .assets[].name" \
  "$(cat "$FAKE_GH/calls")"

new_gh
expect_eq "a release not published stops the run" 1 "$(preflight "" "" "")"
expect_log "and names the way out" "::error::.*libmpv-r99 is not published.*resolve_libmpv_run.sh"

new_gh
release "${assets[@]:1}"
expect_eq "a release without one of its assets stops the run" 1 "$(preflight "" "" "")"
expect_log "and names it" "::error::.*has no ${assets[0]}"

# A row with no SHA yet (a platform the next release adds) is not pinned:
# the release need not have it.
cp hook/build.dart "$scratch/build.dart.pinned"
sed -i "s/^const _sha256 = <String, String>{\$/&\\n  'libmpv_future.so': '',/" hook/build.dart
grep -q "^  'libmpv_future.so': ''," hook/build.dart
new_gh
release "${assets[@]}"
expect_eq "a row not pinned yet is not asked of the release" 0 "$(preflight "" "" "")"
cp "$scratch/build.dart.pinned" hook/build.dart

# webOS and tvOS take their libmpv from the same release, pinned in
# webos/CMakeLists.txt and tvos/Package.swift: a release without one fails
# every build of that platform.
for outside in libmpv_webos-armv7l.so libmpv_tvos.xcframework.zip; do
  new_gh
  kept=()
  for a in "${assets[@]}"; do [[ "$a" == "$outside" ]] || kept+=("$a"); done
  release "${kept[@]}"
  expect_eq "a release without $outside stops the run" 1 "$(preflight "" "" "")"
  expect_log "and names it" "::error::.*has no $outside"
done

# A webOS SHA-256 not pinned yet is not asked of the release.
cp webos/CMakeLists.txt "$scratch/CMakeLists.txt.pinned"
sed -i 's/^set(MAK_LIBMPV_SHA256 "[0-9a-f]*")$/set(MAK_LIBMPV_SHA256 "")/' webos/CMakeLists.txt
grep -q '^set(MAK_LIBMPV_SHA256 "")$' webos/CMakeLists.txt
new_gh
kept=()
for a in "${assets[@]}"; do [[ "$a" == libmpv_webos-armv7l.so ]] || kept+=("$a"); done
release "${kept[@]}"
expect_eq "a webOS libmpv not pinned yet is not asked of the release" 0 "$(preflight "" "" "")"
cp "$scratch/CMakeLists.txt.pinned" webos/CMakeLists.txt

# Each of the two files names its release: one left behind the pin stops
# the run, as its builds would download from another release.
cp tvos/Package.swift "$scratch/Package.swift.pinned"
sed -i 's/^let release = "libmpv-r99"$/let release = "libmpv-r98"/' tvos/Package.swift
new_gh
release "${assets[@]}"
expect_eq "a tvOS package left on another release stops the run" 1 "$(preflight "" "" "")"
expect_log "and names both" "::error::.*tvos/Package.swift pins libmpv-r98.*libmpv-r99"
cp "$scratch/Package.swift.pinned" tvos/Package.swift

new_gh
touch "$FAKE_GH/down"
expect_eq "a release lookup GitHub cannot answer only warns" 0 "$(preflight "" "" "")"
expect_log "with a warning" "::warning::"

# The libmpv-scripts run 4242, finished with $1, null while it goes on. $2 is
# the result of its Collect release, null before its end.
scripts_run() {
  jq -n --arg end "$1" '{id: 4242, head_sha: "abc123", head_branch: "release/r99",
    conclusion: (if $end == "null" then null else $end end)}' > "$FAKE_GH/run/4242.json"
  [[ -z "${2:-}" ]] || jq -n --arg end "$2" '{jobs: [{name: "Build macOS", conclusion: "success"},
    {name: "Collect release", conclusion: (if $end == "null" then null else $end end)},
    {name: "Verify macOS", conclusion: null}]}' > "$FAKE_GH/jobs/4242.json"
}

new_gh
scripts_run success
expect_eq "a green libmpv-scripts run passes" 0 "$(preflight 4242 scripts-token "")"
expect_log "and says which build is under test" "run 4242: release/r99 at abc123"
expect_eq "looked up with LIBMPV_SCRIPTS_TOKEN, leaving the pinned release alone" \
  "scripts-token api repos/ales-drnz/libmpv-scripts/actions/runs/4242" \
  "$(cut -d' ' -f1-3 "$FAKE_GH/calls")"

new_gh
scripts_run success
expect_eq "a libmpv-scripts run without the token stops the run" 1 "$(preflight 4242 "" "")"
expect_log "and names the secret" "::error::LIBMPV_SCRIPTS_RUN is set but LIBMPV_SCRIPTS_TOKEN is not"

new_gh
scripts_run success
echo scripts-token > "$FAKE_GH/expired"
expect_eq "an expired token stops the run" 1 "$(preflight 4242 scripts-token "")"
expect_log "and says it expired" "::error::LIBMPV_SCRIPTS_TOKEN was refused (HTTP 401).*expired"

new_gh
expect_eq "a run the token cannot see stops the run" 1 "$(preflight 4242 scripts-token "")"
expect_log "and says so" "::error::.*run 4242.*HTTP 404"

new_gh
scripts_run failure
expect_eq "a run that failed stops the run" 1 "$(preflight 4242 scripts-token "")"
expect_log "and says so" "::error::libmpv-scripts run 4242 did not succeed (failure)"

# The libraries are whole once Collect release is done: the checks of the
# Build go on beside the jobs here.
new_gh
scripts_run null success
expect_eq "a run that goes on past Collect release passes" 0 "$(preflight 4242 scripts-token "")"
expect_log "and says it goes on" "run 4242: release/r99 at abc123, still going"
new_gh
scripts_run null null
expect_eq "a run that goes on before its end stops the run" 1 "$(preflight 4242 scripts-token "")"
expect_log "and says so" "::error::libmpv-scripts run 4242 has no finished Collect release"
new_gh
scripts_run null skipped
expect_eq "a run that skipped it too" 1 "$(preflight 4242 scripts-token "")"
new_gh
scripts_run failure success
expect_eq "a run that failed after it too" 1 "$(preflight 4242 scripts-token "")"
expect_log "and says so" "::error::libmpv-scripts run 4242 did not succeed (failure)"
new_gh
scripts_run null
expect_eq "jobs that cannot be read stop the run" 1 "$(preflight 4242 scripts-token "")"
expect_log "and says so" "::error::.*run 4242.*HTTP 404"

# The jobs ask with the same script (.github/actions/libmpv-from-run), which
# has nothing to warn of: no answer is no library.
ready() {
  GH_TOKEN=scripts-token bash "$repo_root/scripts/ci/build_ready.sh" 4242 > "$FAKE_GH/log" 2>&1 && echo 0 || echo $?
}
new_gh
scripts_run null success
expect_eq "the script alone passes the same run" 0 "$(ready)"
new_gh
scripts_run cancelled success
expect_eq "refuses one that was cancelled" 1 "$(ready)"
new_gh
touch "$FAKE_GH/down"
expect_eq "and tells no answer apart" 2 "$(ready)"
expect_eq "libmpv-from-run asks it" 1 \
  "$(grep -c 'scripts/ci/build_ready.sh' "$repo_root/.github/actions/libmpv-from-run/action.yml")"

new_gh
touch "$FAKE_GH/down"
expect_eq "a run lookup GitHub cannot answer only warns" 0 \
  "$(preflight 4242 scripts-token "")"
expect_log "with a warning" "::warning::"

new_gh
expect_eq "a fork without the token checks the pinned release" 1 \
  "$(preflight 4242 "" true)"
expect_log "and warns about the fallback" "::warning::No LIBMPV_SCRIPTS_TOKEN on a fork"

new_gh
release "${assets[@]}"
expect_eq "and passes when it is published" 0 "$(preflight 4242 "" true)"

finish
