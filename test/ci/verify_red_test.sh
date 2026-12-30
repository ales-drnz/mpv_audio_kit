#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Tests scripts/ci/verify_red.sh on a made-up repository, with a flutter on
# PATH whose every test passes: what the script must not take for a red.
#
#   bash test/ci/verify_red_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
script="$repo_root/scripts/ci/verify_red.sh"

fake="$scratch/bin"
mkdir -p "$fake"
printf '#!/usr/bin/env bash\necho "00:00 +1: All tests passed!"\n' > "$fake/flutter"
chmod +x "$fake/flutter"

repo="$scratch/repo"
mkdir -p "$repo/test/unit/player" "$repo/lib/src/internals/library" "$repo/scripts/ci"
cd "$repo"
git init -q
git config user.email ci@example.com
git config user.name CI
printf "test('a pause stays a pause', () {});\n" > test/unit/player/pause_test.dart
printf 'name: fake\n' > pubspec.yaml
printf '// lib\n' > lib/a.dart
printf "const String libmpvRelease = 'r27';\n" > lib/src/internals/library/libmpv_release.dart
printf '# script\n' > scripts/ci/a.sh
git add -A
git commit -qm "base"
base="$(git rev-parse HEAD)"

# A fix of a CI script whose Red quotes a unit test: lib is the same on the
# parent, so the test cannot be red there.
printf '# script, fixed\n' > scripts/ci/a.sh
git commit -qam "$(printf 'fix(ci): the script\n\nRed: CI 1, "pause_test.dart passes on the parent".\nGreen: CI 2.')"

status=0
out="$(PATH="$fake:$PATH" bash "$script" "$base..HEAD" 2>&1)" || status=$?
expect_eq "a fix outside lib: exit 0" 0 "$status"
expect_eq "a fix outside lib: skipped with a notice" 1 \
  "$(grep -c 'changes nothing the unit tests run, skipped' <<<"$out" || true)"
expect_eq "a fix outside lib: the summary" \
  "Red by machine: 0 fix commits checked, 0 never red" "$(tail -1 <<<"$out")"

# A fix of lib with the same Red: checked, and a test that passes is caught.
printf '// lib, fixed\n' > lib/a.dart
git commit -qam "$(printf 'fix: a pause\n\nRed: pause_test -1.\nGreen: pause_test +1.')"
status=0
out="$(PATH="$fake:$PATH" bash "$script" "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a fix of lib whose test passes on the parent: exit 1" 1 "$status"
expect_eq "a fix of lib: never red" 1 "$(grep -c 'so it was never red' <<<"$out" || true)"

# A fix of lib whose Red names a runtime test: without --runtime it names
# no unit test, with it the test runs on the parent, against a real libmpv.
mkdir -p test/runtime/transport
printf "test('a seek lands', () {});\n" > test/runtime/transport/seek_test.dart
git add -A
git commit -qm "a runtime test"
printf '// lib, fixed again\n' > lib/a.dart
git commit -qam "$(printf 'fix: a seek\n\nRed: seek_test -1.\nGreen: seek_test +1.')"
# The fake records the libmpv the tree's pubspec points at, none if none.
printf '#!/usr/bin/env bash\n{ grep -o "libmpv: .*" pubspec.yaml || echo "libmpv: none"; } >> %q\necho "00:00 +1: All tests passed!"\n' \
  "$scratch/defines" > "$fake/flutter"
status=0
out="$(PATH="$fake:$PATH" bash "$script" "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a runtime test without --runtime: exit 0" 0 "$status"
expect_eq "a runtime test without --runtime: skipped" 1 \
  "$(grep -c 'names no test it runs, skipped' <<<"$out" || true)"

: > "$scratch/defines"
status=0
out="$(PATH="$fake:$PATH" bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a runtime test with --runtime: exit 1" 1 "$status"
expect_eq "a runtime test with --runtime: never red" 1 \
  "$(grep -c 'seek_test.dart passes on the parent' <<<"$out" || true)"
expect_eq "a runtime test runs on the parent's own pin" "libmpv: none" \
  "$(cat "$scratch/defines")"

: > "$scratch/defines"
status=0
out="$(PATH="$fake:$PATH" VERIFY_RED_LIBMPV=/opt/run/libmpv.so MAK_LIBMPV_RELEASE=r27 bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a runtime test runs on VERIFY_RED_LIBMPV of the parent's release" \
  "libmpv: /opt/run/libmpv.so" "$(cat "$scratch/defines")"

# The run's libmpv is r28 and the parent is pinned to r27: the player would
# refuse it at bring-up, so the parent takes its own pin.
: > "$scratch/defines"
status=0
out="$(PATH="$fake:$PATH" VERIFY_RED_LIBMPV=/opt/run/libmpv.so MAK_LIBMPV_RELEASE=r28 bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a parent pinned to another release runs on its own pin" \
  "libmpv: none" "$(cat "$scratch/defines")"

# A libmpv the parent refuses fails every test at bring-up: not a red.
cp "$fake/flutter" "$scratch/flutter.pass"
printf '#!/usr/bin/env bash\necho "00:01 +0 -1: a seek lands [E]"\necho "PlayerInitException: libmpv reports \\"mpv v0.42.0+r28\\", and this mpv_audio_kit runs on libmpv-r27 only"\nexit 1\n' > "$fake/flutter"
status=0
out="$(PATH="$fake:$PATH" VERIFY_RED_LIBMPV=/opt/run/libmpv.so bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a refused libmpv: exit 1" 1 "$status"
expect_eq "a refused libmpv: not taken for a red" 0 \
  "$(grep -c 'fails on the parent' <<<"$out" || true)"
expect_eq "a refused libmpv: said so" 1 \
  "$(grep -c 'ran on a libmpv the parent refuses' <<<"$out" || true)"
cp "$scratch/flutter.pass" "$fake/flutter"

# A red seen on another platform cannot be checked on Linux: skipped.
printf '// lib, fixed for Windows\n' > lib/a.dart
git commit -qam "$(printf 'fix: a drive path\n\nRed: Test (Windows) of run 1, seek_test.dart: expected a URI, got null.\nGreen: seek_test on Linux.')"
status=0
out="$(PATH="$fake:$PATH" bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a red on Windows: exit 0" 0 "$status"
expect_eq "a red on Windows: skipped with a notice" 1 \
  "$(grep -c 'red on another platform, skipped' <<<"$out" || true)"
git reset -q --hard HEAD~1

# A Red seen on Linux and on macOS is Linux's too: checked.
printf '// lib, fixed for both\n' > lib/a.dart
git commit -qam "$(printf 'fix: a seek on both\n\nRed: Test (Linux) and Test (macOS): seek_test.dart -1.\nGreen: seek_test +1.')"
status=0
out="$(PATH="$fake:$PATH" bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a red on Linux and macOS: not skipped" 0 \
  "$(grep -c 'red on another platform, skipped' <<<"$out" || true)"
expect_eq "a red on Linux and macOS: checked" 1 \
  "$(grep -c 'seek_test.dart passes on the parent' <<<"$out" || true)"
git reset -q --hard HEAD~1

# A runtime red seen against the library of one Build of the release
# cannot be checked on another: a later Build may carry the other half of
# the fix, and the parent then passes. Skipped, unless the run's Build is
# that one.
printf '// lib, fixed with the core\n' > lib/a.dart
git commit -qam "$(printf 'fix: a seek with the core\n\nRed: seek_test.dart failed against the library of Build 111.\nGreen: seek_test +1.')"
status=0
out="$(PATH="$fake:$PATH" VERIFY_RED_BUILD=222 bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a red of another Build: exit 0" 0 "$status"
expect_eq "a red of another Build: skipped with a notice" 1 \
  "$(grep -c 'red against the library of Build 111, not the run.s 222' <<<"$out" || true)"
status=0
out="$(PATH="$fake:$PATH" VERIFY_RED_BUILD=111 bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a red of the run's Build: checked" 1 \
  "$(grep -c 'seek_test.dart passes on the parent' <<<"$out" || true)"
status=0
out="$(PATH="$fake:$PATH" bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a red of a Build, no run Build: checked" 1 \
  "$(grep -c 'seek_test.dart passes on the parent' <<<"$out" || true)"
git reset -q --hard HEAD~1
# The same said across two lines, as a wrapped body has it.
printf '// lib, fixed with the core\n' > lib/a.dart
git commit -qam "$(printf 'fix: a seek with the core\n\nRed: seek_test.dart failed against\nthe library of Build 111.\nGreen: seek_test +1.')"
status=0
out="$(PATH="$fake:$PATH" VERIFY_RED_BUILD=222 bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a red of another Build, wrapped: exit 0" 0 "$status"
expect_eq "a red of another Build, wrapped: skipped with a notice" 1 \
  "$(grep -c 'red against the library of Build 111, not the run.s 222' <<<"$out" || true)"
git reset -q --hard HEAD~1

# A runtime test that skips itself where its setup is missing (the
# network lab without MAK_NETLAB) runs nothing on the parent: no red to
# check, and not one that passes.
printf '// lib, fixed in the lab\n' > lib/a.dart
git commit -qam "$(printf 'fix: a seek in the lab\n\nRed: seek_test.dart -1.\nGreen: seek_test +1.')"
printf '#!/usr/bin/env bash\necho "00:00 +0: seek lands"\necho "  Skip: set MAK_NETLAB to the fixtures folder"\necho "00:00 +0 ~1: All tests skipped."\n' > "$fake/flutter"
status=0
out="$(PATH="$fake:$PATH" bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || status=$?
expect_eq "a test skipped on the parent: exit 0" 0 "$status"
expect_eq "a test skipped on the parent: not never red" 0 \
  "$(grep -c 'so it was never red' <<<"$out" || true)"
expect_eq "a test skipped on the parent: a notice" 1 \
  "$(grep -c 'seek_test.dart skipped all its tests on the parent' <<<"$out" || true)"
cp "$scratch/flutter.pass" "$fake/flutter"
git reset -q --hard HEAD~1

# Once libmpv-rN is published, the parents pinned to an earlier Build of the
# same rN name a library that was never published: the hook would refuse the
# published one by its SHA-256. They run on the published library, the one
# the checkout pins, checked against its manifest.
asset="libmpv_linux-$(uname -m).so"
manifest() { # sha run
  printf '{"release": "r27", "source": {"run": "%s"}, "assets": {"%s": "%s"}}\n' "$2" "$asset" "$1"
}
published="$(printf 'published' | sha256sum | cut -d' ' -f1)"
mkdir -p tool/codegen hook
printf "// 'https://github.com/o/kit/releases/download/x';\n" > hook/build.dart
manifest "$(printf 'a Build' | sha256sum | cut -d' ' -f1)" 111 > tool/codegen/libmpv_manifest.json
git add -A
git commit -qm "the pin of a Build"
printf '// lib, fixed on the Build\n' > lib/a.dart
git commit -qam "$(printf 'fix: a seek of the Build\n\nRed: seek_test.dart -1.\nGreen: seek_test +1.')"
fix="$(git rev-parse HEAD)"
printf '// lib, fixed with the core of the Build\n' > lib/a.dart
git commit -qam "$(printf 'fix: a seek with the Build\n\nRed: seek_test.dart failed against the library of Build 111.\nGreen: seek_test +1.')"
core="$(git rev-parse HEAD)"
manifest "$published" 222 > tool/codegen/libmpv_manifest.json
git commit -qam "the pin of the release"
# The fake download: the published library, and the URLs it was asked for.
printf '#!/usr/bin/env bash\nwhile (($#)); do case "$1" in -o) out="$2"; shift ;; http*) echo "$1" >> %q ;; esac; shift; done\n[[ -n "${FAKE_CURL_FAILS:-}" ]] && exit 22\nprintf "${FAKE_CURL_BODY:-published}" > "$out"\n' \
  "$scratch/urls" > "$fake/curl"
chmod +x "$fake/curl"

: > "$scratch/defines"
: > "$scratch/urls"
out="$(PATH="$fake:$PATH" bash "$script" --runtime "$fix~1..$fix" 2>&1)" || true
expect_eq "a parent of an unpublished Build runs on the published library" 1 \
  "$(grep -c "libmpv: .*/$asset" "$scratch/defines" || true)"
expect_eq "a parent of an unpublished Build: the release of the pin" \
  "https://github.com/o/kit/releases/download/libmpv-r27/$asset" "$(cat "$scratch/urls")"
expect_eq "a parent of an unpublished Build: checked" 1 \
  "$(grep -c 'seek_test.dart passes on the parent' <<<"$out" || true)"

# Its red was seen on Build 111, and the published library is Build 222.
status=0
out="$(PATH="$fake:$PATH" bash "$script" --runtime "$core~1..$core" 2>&1)" || status=$?
expect_eq "a red of a Build that is not the published one: exit 0" 0 "$status"
expect_eq "a red of a Build that is not the published one: skipped" 1 \
  "$(grep -c 'red against the library of Build 111, not the run.s 222' <<<"$out" || true)"

# The run's library still comes first, and nothing is downloaded.
: > "$scratch/defines"
: > "$scratch/urls"
out="$(PATH="$fake:$PATH" VERIFY_RED_LIBMPV=/opt/run/libmpv.so MAK_LIBMPV_RELEASE=r27 bash "$script" --runtime "$fix~1..$fix" 2>&1)" || true
expect_eq "the run's library comes before the published one" \
  "libmpv: /opt/run/libmpv.so" "$(cat "$scratch/defines")"
expect_eq "the run's library: no download" "" "$(cat "$scratch/urls")"

# Another file than the manifest's is never run.
: > "$scratch/defines"
status=0
out="$(PATH="$fake:$PATH" FAKE_CURL_BODY=other bash "$script" --runtime "$fix~1..$fix" 2>&1)" || status=$?
expect_eq "a download with another SHA-256: exit 1" 1 "$status"
expect_eq "a download with another SHA-256: said so" 1 \
  "$(grep -c "$asset of libmpv-r27 is not the one of the manifest" <<<"$out" || true)"
expect_eq "a download with another SHA-256: not run" "" "$(cat "$scratch/defines")"

# Not published yet, and no run: the parent's own pin, as before.
: > "$scratch/defines"
out="$(PATH="$fake:$PATH" FAKE_CURL_FAILS=1 bash "$script" --runtime "$fix~1..$fix" 2>&1)" || true
expect_eq "no published library: the parent's own pin" "libmpv: none" "$(cat "$scratch/defines")"
rm "$fake/curl"
git reset -q --hard "$fix~2"

# A unit test still runs on the stub, with --runtime too.
: > "$scratch/defines"
out="$(PATH="$fake:$PATH" bash "$script" --runtime "HEAD~3..HEAD~2" 2>&1)" || true
expect_eq "a unit test runs on the stub" 1 \
  "$(grep -c 'libmpv: .*libmpv_stub.so' "$scratch/defines" || true)"

# Two files with one name: a Red that gives the path means that one, and a
# path that is not there is still read as its name, so both are checked.
mkdir -p test/runtime/player
printf "test('a pause is heard', () {});\n" > test/runtime/player/pause_test.dart
git add -A
git commit -qm "a second pause_test"
for red in test/unit/player/pause_test.dart unit/player/pause_test; do
  printf '// lib, %s\n' "$red" > lib/a.dart
  git commit -qam "$(printf 'fix: a pause\n\nRed: %s -1.\nGreen: +1.' "$red")"
  out="$(PATH="$fake:$PATH" bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || true
  expect_eq "a Red with a path ($red): that file" 1 \
    "$(grep -c 'test/unit/player/pause_test.dart passes on the parent' <<<"$out" || true)"
  expect_eq "a Red with a path ($red): not its namesake" 0 \
    "$(grep -c 'test/runtime/player/pause_test.dart passes on the parent' <<<"$out" || true)"
done
for red in pause_test test/gone/pause_test.dart; do
  printf '// lib, %s\n' "$red" > lib/a.dart
  git commit -qam "$(printf 'fix: a pause\n\nRed: %s -1.\nGreen: +1.' "$red")"
  out="$(PATH="$fake:$PATH" bash "$script" --runtime "HEAD~1..HEAD" 2>&1)" || true
  expect_eq "a Red without a path that is there ($red): both files" 2 \
    "$(grep -c 'pause_test.dart passes on the parent' <<<"$out" || true)"
done

finish
