#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# The light checks of CI, before a push: what Analyze and Quality of ci.yml
# find, in the time of a coffee and not after a queue. It runs them all and
# lists the red ones at the end, on half of the cores and with a low
# priority. A green here is no green of CI: the tests that need libmpv, the
# other systems and the builds run there alone.
#
#   scripts/prepush.sh [--quick] [range]
#
# range is what the push sends, by default what the remote branch does not
# have yet, or what origin/main does not. --quick leaves out Red by machine,
# the API docs and the API against pub.dev.
#
# Each check has the name of its step in ci.yml: test/ci/workflows_test.sh
# fails when a step there has no check here and no line in "only in CI".
#
# Only in CI: Install libmpv runtime dependencies, FFmpeg version of the codegen, Codegen options, Publish dry run (its check of
# the versions runs here).
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
if [[ -z "${MAK_PREPUSH_BOUND:-}" ]]; then
  export MAK_PREPUSH_BOUND=1
  half=$(($(nproc) / 2))
  exec nice -n 10 taskset -c "0-$((half > 0 ? half - 1 : 0))" bash "scripts/prepush.sh" "$@"
fi

quick=0
if [[ "${1:-}" == --quick ]]; then quick=1; shift; fi
if [[ -n "${1:-}" ]]; then
  range="$1"
elif git rev-parse -q --verify '@{upstream}' > /dev/null 2>&1; then
  range='@{upstream}..HEAD'
else
  range='origin/main..HEAD'
fi
git rev-list "$range" > /dev/null || exit 2
changed="$(git diff --name-only --no-renames "${range/../...}"; git diff --name-only HEAD)"
touched() { grep -qE "$1" <<<"$changed"; }
logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT
echo "Checking $range ($(git rev-list --count "$range") commits)"

check() { # name, command...
  local name="$1" began=$SECONDS file
  shift
  file="$logs/$(tr -c 'A-Za-z0-9\n' _ <<<"$name")"
  if ("$@") > "$file" 2>&1; then
    echo "  ok    $name ($((SECONDS - began)) s)"
  else
    echo "  RED   $name ($((SECONDS - began)) s)"
    mv "$file" "$file.red"
  fi
}
# A generator that changes what is there: the files as they were before.
drift() { # paths, --, command...
  local paths=() before
  while [[ "$1" != -- ]]; do paths+=("$1"); shift; done
  shift
  state() { git status --porcelain -- "${paths[@]}"; git diff -- "${paths[@]}"; }
  before="$(state)"
  "$@" || return 1
  [[ "$(state)" == "$before" ]] || { git status --porcelain -- "${paths[@]}"; git diff --stat -- "${paths[@]}"; return 1; }
}

dependencies() {
  local package
  flutter pub get && (cd test_app && flutter pub get) || return 1
  for package in metrics data_classes mutation; do dart pub get -C "tool/$package" || return 1; done
}
dart_format() { dart format --output=none --set-exit-if-changed lib test example test_app/lib test_app/integration_test hook tool; }
metrics() {
  ! touched '^tool/metrics/' || (cd tool/metrics && dart test) || return 1
  dart tool/metrics/bin/metrics.dart
}
data_classes() { dart tool/data_classes/bin/data_classes.dart; }
mutation_tool() { (cd tool/mutation && dart test); }
touched_tests() {
  local files=(test/packaging) file
  while read -r file; do [[ -f "$file" ]] && files+=("$file"); done < <(grep -E '^test/unit/.*_test\.dart$' <<<"$changed" | sort -u)
  flutter test "${files[@]}"
}
codegen_lint() {
  # The version of ci.yml, kept in a folder of its own.
  local ruff="${XDG_CACHE_HOME:-$HOME/.cache}/mak-prepush/ruff-0.14.3"
  [[ -x "$ruff/bin/ruff" ]] ||
    { python3 -m venv "$ruff" && "$ruff/bin/pip" install -q ruff==0.14.3; } || return 1
  "$ruff/bin/ruff" check tool/codegen && cd tool/codegen && python3 -m unittest discover -s tests -t .
}
ci_scripts() {
  # Four at a time, each in its own scratch folder.
  printf '%s\n' test/ci/*_test.sh | xargs -P 4 -I{} bash -c \
    'out="$(bash {} 2>&1)" || { echo "== {}"; grep -v "^ok" <<<"$out"; exit 1; }'
}
# A pubspec that takes libmpv from this computer broke CI once.
no_user_defines() {
  ! git grep -nE '^ *user_defines:' HEAD -- '*pubspec.yaml' &&
    ! git diff HEAD -- '*pubspec.yaml' | grep -E '^\+ *user_defines:'
}

# What uses the Dart tools or writes in the tree, one after the other: two of
# them at once disturb each other on .dart_tool.
dart_lane() {
  # Without them format and analyze take each package for another version of
  # the language.
  check "Dependencies of the tool packages" dependencies
  check "Format" dart_format
  check "flutter analyze" flutter analyze
  check "Metrics" metrics
  check "Codegen drift" drift lib/src/generated test/generated -- tool/codegen/regen.sh
  check "Data classes drift" drift lib/src/generated -- data_classes
  ! touched '^tool/mutation/' || check "Mutation tool" mutation_tool
  check "Packaging and touched unit tests" touched_tests
  if ((!quick)); then
    check "Red by machine" scripts/ci/verify_red.sh "$range"
    check "API docs" bash test/docs/dartdoc_test.sh
    check "API against pub.dev" scripts/ci/api_diff.sh
  fi
}
text_lane() {
  check "Versions" scripts/publish.sh --versions
  check "No libmpv of this computer in a pubspec" no_user_defines
  check "tvOS sources in sync" bash scripts/sync_tvos_sources.sh --check
  check "Red and green of the fix commits" scripts/ci/check_trailers.sh "$range"
  check "Codegen lint and tests" codegen_lint
  ! touched '^(scripts|test/ci|\.github)/' || check "CI script tests" ci_scripts
}
before="$(git status --porcelain)"
# A Flutter that is not the pinned one writes its own versions there.
cp test_app/pubspec.lock "$logs/pubspec.lock"
text_lane &
dart_lane
wait
cp "$logs/pubspec.lock" test_app/pubspec.lock

red=0
for file in "$logs"/*.red; do
  [[ -e "$file" ]] || continue
  red=$((red + 1))
  printf '\n── %s\n' "$(basename "$file" .red | tr _ ' ')"
  tail -40 "$file"
done
[[ "$(git status --porcelain)" == "$before" ]] ||
  { echo; echo "The checks changed files of the checkout:"; git status --porcelain; }
if ((red)); then
  printf '\n%s red. Do not push.\n' "$red"
  exit 1
fi
printf '\nGreen in %s s.\n' "$SECONDS"
