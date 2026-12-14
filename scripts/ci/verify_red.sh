#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Checks the red of each fix commit of a range by machine: the unit tests
# its "Red:" paragraph names, run on the parent commit with the test files
# of the commit, must fail. A test that passes there was never red, and
# fails this script. Unit tests run (the folders in $unit_dirs) against a
# stub libmpv. With --runtime the tests that need libmpv run too (the
# folders in $runtime_dirs), against the libmpv the parent pins, or the one
# in VERIFY_RED_LIBMPV (a build of a libmpv-scripts run before its
# release); without it their red stays the one the commit reports. A Red
# seen on another platform (Test (Windows), "on macOS") is skipped: on
# Linux the test may pass on the parent too.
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
  # that platform's: on Linux the test may pass on the parent too.
  if grep -qE 'Test \((Windows|macOS|Web)\)|[Oo]n (Windows|macOS|iOS|tvOS|Android|the web)\b' <<<"$red"; then
    echo "::notice title=Red by machine::${sha:0:7} \"$subject\": red on another platform, skipped"
    continue
  fi
  tree="$(git ls-tree -r --name-only "$sha")"
  tests=()
  while read -r name; do
    name="${name##*/}"
    name="${name%.dart}"
    while read -r path; do
      [[ -n "$path" && "$path" =~ $dirs ]] && tests+=("$path")
    done < <(grep -E "(^|/)$name\.dart$" <<<"$tree" || true)
  done < <(grep -Eo '[A-Za-z0-9_./-]*_test(\.dart)?' <<<"$red" | sort -u || true)
  if [[ ${#tests[@]} -eq 0 ]]; then
    echo "::notice title=Red by machine::${sha:0:7} \"$subject\": names no test it runs, skipped"
    continue
  fi
  mapfile -t tests < <(printf '%s\n' "${tests[@]}" | sort -u)
  checked=$((checked + 1))

  # The parent, with the test files of the commit.
  git -C "$root" worktree remove --force "$work/tree" >/dev/null 2>&1 || true
  git -C "$root" worktree add --detach "$work/tree" "$sha^" >/dev/null 2>&1
  mapfile -t changed < <(git diff --name-only --diff-filter=AM "$sha^" "$sha" -- test)
  if [[ ${#changed[@]} -gt 0 ]]; then
    git -C "$work/tree" checkout "$sha" -- "${changed[@]}"
  fi
  # The stub for unit tests alone; a runtime test gets a real libmpv.
  libmpv="$work/libmpv_stub.so"
  if printf '%s\n' "${tests[@]}" | grep -qE "$runtime_dirs"; then
    libmpv="${VERIFY_RED_LIBMPV:-}"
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
