#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Checks the red of each fix commit of a range by machine: the tests
# its "Red:" paragraph names, run on the parent commit with the test files
# of the commit, must fail. A test that passes there was never red, and
# fails this script. Unit tests run (the folders in $unit_dirs) against a
# stub libmpv. With --runtime the tests that need libmpv run too (the
# folders in $runtime_dirs), against the libmpv the parent pins, or the one
# in VERIFY_RED_LIBMPV (a build of a libmpv-scripts run before its
# release); without it their red stays the one the commit reports. A parent
# that pins an earlier Build of the release the checkout pins, a library
# nobody published, takes the published one. A Red
# seen on another platform (Test (Windows), "on macOS") is skipped: on
# Linux the test may pass on the parent too. A test file that skips all its
# tests on the parent (the network lab without MAK_NETLAB) is skipped too.
# A fix commit that names no test it runs, or changes nothing in lib and hook
# (a CI script), is skipped with a notice. Red means a test ran and failed:
# a test that only fails to compile on the parent (it calls what the fix
# adds) warns, and a run that never got to the tests (a timeout, pub or the
# build hook) fails as a test that passes does.
#
#   scripts/ci/verify_red.sh [--runtime] [range]   (origin/main..HEAD by default)
#
# Needs flutter and a C compiler: the unit tests run against a stub libmpv
# (the build hook's libmpv user define), which no unit test calls. The
# runtime tests need what Test (Linux) installs for libmpv.
set -euo pipefail
runtime=0
if [[ "${1:-}" == --runtime ]]; then
  runtime=1
  shift
fi
range="${1:-origin/main..HEAD}"
unit_dirs='^test/(unit|packaging)/'
runtime_dirs='^test/(runtime|media_session)/'
dirs="$unit_dirs"
((runtime)) && dirs="($unit_dirs|$runtime_dirs)"
root="$(git rev-parse --show-toplevel)"
if ! git rev-list "$range" > /dev/null 2>&1; then
  echo "::error title=Red by machine::the range $range does not resolve"
  exit 1
fi
work="$(mktemp -d)"
trap 'git -C "$root" worktree remove --force "$work/tree" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

# The paragraph of message $1 that starts with a line matching $2.
paragraph() {
  awk -v re="$2" '
    found && /^[[:space:]]*$/ { exit }
    found && /^(Red|Green)[^[:alnum:]]/ { exit }
    found { print; next }
    $0 ~ re { found = 1; print }
  ' <<<"$1"
}

printf 'int mak_stub;\n' > "$work/stub.c"
cc -shared -fPIC -o "$work/libmpv_stub.so" "$work/stub.c"

manifest=tool/codegen/libmpv_manifest.json
asset="libmpv_linux-$(uname -m).so"

# The release that commit $1 pins, or nothing. The file was one folder up
# before 0.11.0.
pin_of() {
  local folder
  for folder in library/ ""; do
    git -C "$root" show "$1:lib/src/internals/${folder}libmpv_release.dart" 2>/dev/null |
      sed -n "s/^const String libmpvRelease = '\(.*\)';$/\1/p" || true
  done | head -1
}

# Field $2 of the manifest of commit $1, or nothing.
manifest_of() {
  git -C "$root" show "$1:$manifest" 2>/dev/null |
    jq -r --arg asset "$asset" "$2 // empty" 2>/dev/null || true
}

# The release, the library and the Build of the checkout's pin.
pin="$(pin_of HEAD)"
pin_sha="$(manifest_of HEAD '.assets[$asset]')"
pin_build="$(manifest_of HEAD .source.run)"

# Whether commit $1 pins an earlier Build of the checkout's release.
pins_unpublished() {
  local sha
  [[ -n "$pin" && -n "$pin_sha" && "$(pin_of "$1")" == "$pin" ]] || return 1
  sha="$(manifest_of "$1" '.assets[$asset]')"
  [[ -n "$sha" && "$sha" != "$pin_sha" ]]
}

# Downloads the published library of the checkout's pin once, to
# $work/$asset. Returns 1 when there is none to download, 2 when it is not
# the one of the manifest.
published() {
  local repo
  if [[ ! -f "$work/$asset" ]]; then
    repo="$(sed -n 's#.*https://github\.com/\([^/]*/[^/]*\)/releases/download/.*#\1#p' \
      "$root/hook/build.dart" | head -n 1)"
    curl -fsSL --retry 3 -o "$work/$asset.part" \
      "https://github.com/$repo/releases/download/libmpv-$pin/$asset" || return 1
    mv "$work/$asset.part" "$work/$asset"
  fi
  [[ "$(sha256sum "$work/$asset" | cut -d' ' -f1)" == "$pin_sha" ]] || return 2
}

failures=0
checked=0
while read -r sha; do
  subject="$(git log -1 --format=%s "$sha")"
  [[ "$subject" =~ ^fix(\([^\)]*\))?!?: ]] || continue
  red="$(paragraph "$(git log -1 --format=%b "$sha")" '^Red:')"
  [[ -n "$red" ]] || continue
  # A fix outside lib and hook (a CI script) leaves the parent's lib as it
  # is: a unit test its Red quotes cannot be red there.
  if [[ -z "$(git diff --name-only "$sha^" "$sha" -- lib hook)" ]]; then
    echo "::notice title=Red by machine::${sha:0:7} \"$subject\": changes nothing the unit tests run, skipped"
    continue
  fi
  # A red seen in the job of another platform, or said to be on one, is
  # that platform's: on Linux the test may pass on the parent too. A Red
  # that names Linux as well was seen here, and is checked.
  if grep -qE 'Test \((Windows|macOS|Web)\)|[Oo]n (Windows|macOS|iOS|tvOS|Android|the web)\b' <<<"$red" &&
    ! grep -qE 'Test \(Linux\)|[Oo]n Linux\b' <<<"$red"; then
    echo "::notice title=Red by machine::${sha:0:7} \"$subject\": red on another platform, skipped"
    continue
  fi
  tree="$(git ls-tree -r --name-only "$sha")"
  tests=()
  while read -r name; do
    name="${name%.dart}"
    # Two files can share a name, in test/unit and in test/runtime: a Red
    # that gives the path means that one. A path that is not there is read
    # as its name alone.
    grep -qE "(^|/)$name\.dart$" <<<"$tree" || name="${name##*/}"
    while read -r path; do
      [[ -n "$path" && "$path" =~ $dirs ]] && tests+=("$path")
    done < <(grep -E "(^|/)$name\.dart$" <<<"$tree" || true)
  done < <(grep -Eo '[A-Za-z0-9_./-]*_test(\.dart)?' <<<"$red" | sort -u || true)
  if [[ ${#tests[@]} -eq 0 ]]; then
    echo "::notice title=Red by machine::${sha:0:7} \"$subject\": names no test it runs, skipped"
    continue
  fi
  mapfile -t tests < <(printf '%s\n' "${tests[@]}" | sort -u)
  # A runtime red seen against the library of one Build (its Red says
  # "against the library of Build N") holds for that library: a later Build
  # of the release may carry the core's half of the fix, and the parent then
  # passes with it. Checked only on that Build (VERIFY_RED_BUILD, the run's,
  # or the published one for a parent that takes the published library).
  build="${VERIFY_RED_BUILD:-}"
  if [[ -z "$build" && -z "${VERIFY_RED_LIBMPV:-}" ]] && pins_unpublished "$sha^"; then
    build="$pin_build"
  fi
  built="$(tr -s '[:space:]' ' ' <<<"$red" | grep -Eo 'against the library of Build [0-9]+' | grep -Eo '[0-9]+$' | sort -u || true)"
  if [[ -n "$built" && -n "$build" ]] && ! grep -qx "$build" <<<"$built"; then
    kept=()
    for t in "${tests[@]}"; do
      if [[ "$t" =~ $runtime_dirs ]]; then
        echo "::notice title=Red by machine::${sha:0:7} \"$subject\": $t red against the library of Build $(head -1 <<<"$built"), not the run's $build, skipped"
      else
        kept+=("$t")
      fi
    done
    [[ ${#kept[@]} -gt 0 ]] || continue
    tests=("${kept[@]}")
  fi
  checked=$((checked + 1))

  # The parent, with the test files of the commit.
  git -C "$root" worktree remove --force "$work/tree" >/dev/null 2>&1 || true
  git -C "$root" worktree add --detach "$work/tree" "$sha^" >/dev/null 2>&1
  mapfile -t changed < <(git diff --name-only --diff-filter=AM "$sha^" "$sha" -- test)
  if [[ ${#changed[@]} -gt 0 ]]; then
    git -C "$work/tree" checkout "$sha" -- "${changed[@]}"
  fi
  # The stub for unit tests alone; a runtime test gets a real libmpv. The
  # libmpv of the run (VERIFY_RED_LIBMPV, of release MAK_LIBMPV_RELEASE)
  # only on a parent pinned to that release: the player refuses any other
  # at bring-up, and every test would fail for that alone. A parent pinned
  # to another release takes its own pin, as the hook downloads it.
  libmpv="$work/libmpv_stub.so"
  if printf '%s\n' "${tests[@]}" | grep -qE "$runtime_dirs"; then
    libmpv="${VERIFY_RED_LIBMPV:-}"
    parent_pin="$(pin_of "$sha^")"
    if [[ -n "$libmpv" && -n "$parent_pin" && -n "${MAK_LIBMPV_RELEASE:-}" &&
      "$parent_pin" != "$MAK_LIBMPV_RELEASE" ]]; then
      echo "Red by machine: ${sha:0:7} parent pinned to $parent_pin, not the run's $MAK_LIBMPV_RELEASE: its own pin"
      libmpv=""
    fi
    # Its own pin is a Build of the release that was never published: the
    # hook would refuse the published library by its SHA-256.
    if [[ -z "$libmpv" ]] && pins_unpublished "$sha^"; then
      got=0
      published || got=$?
      if ((got == 2)); then
        echo "::error title=Red by machine::$asset of libmpv-$pin is not the one of the manifest"
        failures=$((failures + 1))
        continue
      fi
      ((got)) || libmpv="$work/$asset"
    fi
  fi
  if [[ -n "$libmpv" ]]; then
    printf '\nhooks:\n  user_defines:\n    mpv_audio_kit:\n      libmpv: %s\n' \
      "$libmpv" >> "$work/tree/pubspec.yaml"
  fi

  for t in "${tests[@]}"; do
    if [[ ! -f "$work/tree/$t" ]]; then
      echo "::notice title=Red by machine::${sha:0:7}: $t is not in the commit's test files, skipped"
      continue
    fi
    status=0
    # The expanded reporter on every machine: on GitHub Actions flutter test
    # picks its own, which marks a failure otherwise.
    (cd "$work/tree" && timeout 900 flutter test --reporter expanded "$t" > "$work/log" 2>&1) || status=$?
    # A test that ran and failed is marked [E] on its own line; a file
    # that does not compile is marked on its "loading" line.
    ran="$(grep -E '\[E\]' "$work/log" | grep -v ': loading ' | head -1 || true)"
    loading="$(grep -E ': loading .*\[E\]' "$work/log" | head -1 || true)"
    # A libmpv of another release than the parent's pin: no test of the
    # fix ran. A pin not yet published: nothing to download.
    if grep -qE 'runs on libmpv-r[0-9]+ only' "$work/log"; then
      echo "::error title=Red by machine::${sha:0:7} \"$subject\": $t ran on a libmpv the parent refuses, so its red is not checked"
      grep -m1 -E 'runs on libmpv-r[0-9]+ only' "$work/log"
      failures=$((failures + 1))
      continue
    fi
    if grep -qE 'HTTP 404 for .*/libmpv-r[0-9]+/' "$work/log"; then
      echo "::notice title=Red by machine::${sha:0:7} \"$subject\": the parent's libmpv release is not published, $t skipped"
      continue
    fi
    # A test that skips itself where its setup is missing (the network lab
    # without MAK_NETLAB) ran nothing: its red stays the one the commit
    # reports, as without --runtime.
    if [[ $status -eq 0 ]] && grep -qE '~[0-9]+: All tests skipped\.' "$work/log"; then
      echo "::notice title=Red by machine::${sha:0:7} \"$subject\": $t skipped all its tests on the parent, its red is the one the commit reports"
      continue
    fi
    if [[ $status -eq 0 ]]; then
      echo "::error title=Red by machine::${sha:0:7} \"$subject\": $t passes on the parent with the commit's tests, so it was never red"
      tail -5 "$work/log"
      failures=$((failures + 1))
    elif [[ -n "$ran" ]]; then
      echo "Red by machine: ${sha:0:7} $t fails on the parent: $ran"
    elif [[ -n "$loading" ]]; then
      echo "::warning title=Red by machine::${sha:0:7} \"$subject\": $t does not compile on the parent, a red that runs no test"
    else
      echo "::error title=Red by machine::${sha:0:7} \"$subject\": $t did not run on the parent (exit $status), so its red is not checked"
      tail -5 "$work/log"
      failures=$((failures + 1))
    fi
  done
done < <(git rev-list --no-merges --reverse "$range")

echo "Red by machine: $checked fix commits checked, $failures never red"
exit $(( failures > 0 ))
