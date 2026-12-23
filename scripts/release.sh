#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

# =============================================================================
# release.sh
#
# Releases the commit checked out here, in this order, and stops at the first
# step that fails:
#
#   1. the checks: the version given is the one of pubspec.yaml, the commit
#      comes after the main of the remote, scripts/publish.sh finds nothing
#      out of place, the publish dry run has no warning, and the release gate
#      of libmpv-scripts finds the complete check and the CI green on this
#      very commit, with the Build the pinned libmpv comes from;
#   2. main moves forward to the commit, and is read back;
#   3. scripts/publish.sh publishes the package, which asks before it uploads;
#   4. pub.dev is asked until it has the version;
#   5. the annotated tag v<version> goes on the commit, and is read back.
#
# Every step names the commit found at the start, never a branch: the tag of
# a release once came close to the wrong commit, when the commands went on
# after a merge that had failed.
#
# Usage (from anywhere):
#   scripts/release.sh --check              step 1, which changes nothing
#   scripts/release.sh --publish <version>  the release
#   scripts/release.sh --tag <version>      step 5 alone, for a release that
#                                           stopped after it was published
#
# Reads from the environment:
#   LIBMPV_SCRIPTS   a checkout of libmpv-scripts, for its release gate;
#                    ../libmpv-scripts by default
#   RELEASE_ROOT, RELEASE_REMOTE, RELEASE_WAIT   for the tests: the package,
#                    the remote (origin), the seconds between two questions to
#                    pub.dev (10)
# =============================================================================

set -euo pipefail

usage() {
  echo "usage: scripts/release.sh --check | --publish <version> | --tag <version>" >&2
  exit 2
}
mode="${1:-}" asked="${2:-}"
case "$mode" in
  --check) [[ $# == 1 ]] || usage ;;
  --publish | --tag) [[ $# == 2 && -n "$asked" ]] || usage ;;
  *) usage ;;
esac

root="${RELEASE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
remote="${RELEASE_REMOTE:-origin}"
cd "$root"

stop() {
  echo "release: $1" >&2
  exit 1
}
step() { echo "release: $1"; }

commit="$(git rev-parse HEAD)"
version="$(tr -d '\r' < pubspec.yaml | sed -n 's/^version: *\([^ ]*\) *$/\1/p')"
name="$(tr -d '\r' < pubspec.yaml | sed -n 's/^name: *\([^ ]*\) *$/\1/p')"
[[ -n "$version" && -n "$name" ]] || stop "pubspec.yaml has no name or no version"
[[ "$mode" == --check || "$asked" == "$version" ]] ||
  stop "asked for $asked, and pubspec.yaml says $version"
tag="v$version"

# The commit $1 of the remote points to, a tag followed to its commit.
on_remote() {
  local lines
  lines="$(git ls-remote "$remote" "$1" "$1^{}")" || stop "could not ask $remote for $1"
  tail -n 1 <<<"$lines" | cut -f1
}
# 0 when pub.dev has the version, 1 when it does not.
on_pub_dev() {
  local body
  body="$(curl -fsS "https://pub.dev/api/packages/$name")" || return 1
  jq -e --arg v "$version" 'any(.versions[]; .version == $v)' <<<"$body" > /dev/null
}

checks() {
  local main build gate said check
  git fetch -q "$remote" main || stop "could not fetch main from $remote"
  main="$(on_remote refs/heads/main)"
  [[ -n "$main" ]] || stop "$remote has no main"
  git merge-base --is-ancestor "$main" "$commit" ||
    stop "main of $remote (${main:0:8}) is not behind ${commit:0:8}: it cannot move forward to it"

  bash scripts/publish.sh --check || stop "the package is not ready, for the reasons above"
  bash scripts/publish.sh --dry-run || stop "the publish dry run failed, or has a warning"

  build="$(jq -r '.source.run // empty' tool/codegen/libmpv_manifest.json)"
  [[ -n "$build" ]] || stop "tool/codegen/libmpv_manifest.json does not name the Build of its libraries"
  gate="${LIBMPV_SCRIPTS:-../libmpv-scripts}/.github/ci/release_gate.sh"
  [[ -f "$gate" ]] || stop "no release gate at $gate: set LIBMPV_SCRIPTS to a checkout of libmpv-scripts"
  said="$(bash "$gate" "$build" "$commit")" || stop "the release gate says no"
  echo "$said"
  # The gate of an older checkout ignores the commit it is given.
  for check in "Complete check of Build $build" "CI"; do
    grep -qE "^$check (on|of) the kit at ${commit:0:8}: green" <<<"$said" ||
      stop "the release gate did not check ${commit:0:8}: update the checkout of libmpv-scripts"
  done
  [[ "$(git rev-parse HEAD)" == "$commit" ]] || stop "the checkout moved from ${commit:0:8} during the checks"
}

tag_it() {
  local main tagged
  main="$(on_remote refs/heads/main)"
  [[ "$main" == "$commit" ]] ||
    stop "main of $remote is at ${main:0:8} and not at ${commit:0:8}: no tag"
  on_pub_dev || stop "pub.dev does not have $name $version: no tag"
  if ! git rev-parse -q --verify "refs/tags/$tag" > /dev/null; then
    git tag -a "$tag" "$commit" -m "$name $version" || stop "could not make the tag $tag"
  fi
  tagged="$(git rev-parse "refs/tags/$tag^{commit}")"
  [[ "$tagged" == "$commit" ]] || stop "the tag $tag is already on ${tagged:0:8}, not on ${commit:0:8}"
  git push -q "$remote" "refs/tags/$tag" || stop "could not push $tag; run scripts/release.sh --tag $version"
  tagged="$(on_remote "refs/tags/$tag")"
  [[ "$tagged" == "$commit" ]] || stop "$tag of $remote is on ${tagged:0:8}, not on ${commit:0:8}"
  step "$tag is on ${commit:0:8}, on $remote too"
}

if [[ "$mode" == --tag ]]; then
  tag_it
  exit 0
fi

step "$name $version from ${commit:0:8}"
checks
if [[ "$mode" == --check ]]; then
  step "$version is ready to release from ${commit:0:8}; nothing was changed"
  exit 0
fi

# Without force: a main that moved in the meantime refuses it.
git push -q "$remote" "$commit:refs/heads/main" || stop "main did not move: nothing was published"
main="$(on_remote refs/heads/main)"
[[ "$main" == "$commit" ]] || stop "main of $remote is at ${main:0:8} after the push: nothing was published"
step "main is at ${commit:0:8}"

[[ "$(git rev-parse HEAD)" == "$commit" ]] || stop "the checkout moved from ${commit:0:8}: nothing was published"
if ! bash scripts/publish.sh; then
  # The command can fail after pub.dev took the package.
  on_pub_dev && stop "the upload ended in an error, and pub.dev has it: run scripts/release.sh --tag $version"
  stop "the upload ended in an error, and pub.dev does not show $version; nothing is tagged. main is at ${commit:0:8}: wait for the CI of main, which the gate asks for, look at pub.dev again, then run scripts/release.sh --publish $version, or --tag $version if it is there by then"
fi

for try in $(seq 1 30); do
  if on_pub_dev; then break; fi
  [[ "$try" != 30 ]] || stop "pub.dev does not show $version yet: once it does, run scripts/release.sh --tag $version"
  sleep "${RELEASE_WAIT:-10}"
done
step "pub.dev has $name $version"
tag_it
