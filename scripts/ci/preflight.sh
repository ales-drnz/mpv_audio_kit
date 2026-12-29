#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# The preflight of ci.yml's changes job: checks, before any test or build
# starts, that the libmpv the jobs will bundle can be had. Without it each
# job that runs the build hook fails on its own, minutes in, five of them
# on macOS.
#
# With LIBMPV_SCRIPTS_RUN set, the jobs take that libmpv-scripts run's
# libraries (.github/actions/libmpv-from-run): LIBMPV_SCRIPTS_TOKEN must be
# set, still valid (a fine-grained token expires, and GitHub then answers
# 401) and able to read the run, and the run must be green. A pull request
# from a fork gets no secrets and falls back to the pinned release, like
# the action does. Otherwise the release pinned in libmpv_release.dart must
# be published with every asset the hook's checksum table names, and the
# two pinned outside it: the webOS libmpv of webos/CMakeLists.txt and the
# tvOS one of tvos/Package.swift. A lookup that fails for want of GitHub
# only warns: the jobs will try again.
#
# Reads from the environment:
#   LIBMPV_SCRIPTS_RUN    the run the jobs bundle (resolve_libmpv_run.sh),
#                         empty for the pinned release
#   LIBMPV_SCRIPTS_TOKEN  the secret, empty when unset
#   FORK                  "true" on a pull request from a fork
#   GH_TOKEN              the workflow's token, for this repository's releases
#   HOOK                  the build hook, hook/build.dart by default
#   RELEASE_FILE          the pin, lib/src/internals/library/libmpv_release.dart by
#                         default
#   WEBOS_CMAKE           webos/CMakeLists.txt by default
#   TVOS_PACKAGE          tvos/Package.swift by default
#
#   scripts/ci/preflight.sh
set -euo pipefail

scripts_repo=ales-drnz/libmpv-scripts
hook="${HOOK:-hook/build.dart}"
release_file="${RELEASE_FILE:-lib/src/internals/library/libmpv_release.dart}"
webos_cmake="${WEBOS_CMAKE:-webos/CMakeLists.txt}"
tvos_package="${TVOS_PACKAGE:-tvos/Package.swift}"
err="$(mktemp)"
trap 'rm -f "$err"' EXIT

# The HTTP status of the last failed gh call, or nothing for a failure
# that never reached GitHub.
http_status() { sed -n 's/.*(HTTP \([0-9]*\)).*/\1/p' "$err" | tail -n 1; }

check_release() {
  local tag repo names missing=()
  tag="$(sed -n "s/^const String libmpvRelease = '\([^']*\)';/libmpv-\1/p" "$release_file")"
  repo="$(sed -n 's#.*https://github\.com/\([^/]*/[^/]*\)/releases/download/.*#\1#p' "$hook" | head -n 1)"
  if [[ -z "$tag" || -z "$repo" ]]; then
    echo "::error::$release_file has no libmpvRelease or $hook no release URL."
    exit 1
  fi
  if ! names="$(gh api "repos/$repo/releases/tags/$tag" --jq '.assets[].name' 2>"$err")"; then
    if [[ "$(http_status)" == 404 ]]; then
      echo "::error::The pinned libmpv release $tag is not published on $repo. Until it is, CI takes the libmpv-scripts Build of it (scripts/ci/resolve_libmpv_run.sh), which needs LIBMPV_SCRIPTS_TOKEN, or a run given as LIBMPV_SCRIPTS_RUN."
      exit 1
    fi
    echo "::warning::Could not look up the pinned libmpv release $tag: $(cat "$err")"
    return 0
  fi
  # Each of the two names its release itself: one left behind the pin would
  # download from another release, whatever this one holds.
  local own
  for own in "$webos_cmake:^set(MAK_LIBMPV_RELEASE \"\\(.*\\)\")\$" "$tvos_package:^let release = \"\\(.*\\)\"\$"; do
    local file="${own%%:*}" pinned
    [[ -f "$file" ]] || continue
    pinned="$(sed -n "s/${own#*:}/\\1/p" "$file")"
    if [[ "$pinned" != "$tag" ]]; then
      echo "::error::$file pins ${pinned:-no release}, $release_file pins $tag: run scripts/update_libmpv.sh."
      exit 1
    fi
  done
  while read -r asset; do
    grep -qxF -- "$asset" <<<"$names" || missing+=("$asset")
  # A row with no SHA yet is a platform the next release adds: not pinned.
  # webOS and tvOS run no hook: their files pin the asset they download.
  done < <(
    sed -n '/^const _sha256 = /,/^};/p' "$hook" | grep -v "': '',\$" |
      sed -n "s/^ *'\([^']*\)':.*/\1/p"
    if grep -qE '^set\(MAK_LIBMPV_SHA256 "[0-9a-f]+"\)$' "$webos_cmake" 2>/dev/null; then
      echo libmpv_webos-armv7l.so
    fi
    if grep -qE '^let checksum = "[0-9a-f]+"$' "$tvos_package" 2>/dev/null; then
      echo libmpv_tvos.xcframework.zip
    fi
  )
  if (( ${#missing[@]} )); then
    echo "::error::The pinned libmpv release $tag has no ${missing[*]}: its upload may not be finished."
    exit 1
  fi
  echo "The pinned libmpv release $tag is published with every asset the package pins."
}

check_run() {
  local run="$LIBMPV_SCRIPTS_RUN" line sha branch conclusion
  if ! line="$(GH_TOKEN="$LIBMPV_SCRIPTS_TOKEN" gh api "repos/$scripts_repo/actions/runs/$run" \
    --jq '"\(.head_sha) \(.head_branch) \(.conclusion)"' 2>"$err")"; then
    case "$(http_status)" in
      401)
        echo "::error::LIBMPV_SCRIPTS_TOKEN was refused (HTTP 401): it has most likely expired. Renew it, Actions read access on $scripts_repo only, and note its new expiry date."
        exit 1
        ;;
      '')
        echo "::warning::Could not look up libmpv-scripts run $run: $(cat "$err")"
        return 0
        ;;
      *)
        echo "::error::libmpv-scripts run $run cannot be read with LIBMPV_SCRIPTS_TOKEN: $(cat "$err")"
        exit 1
        ;;
    esac
  fi
  read -r sha branch conclusion <<<"$line"
  echo "libmpv-scripts run $run: $branch at $sha, $conclusion"
  if [[ "$conclusion" != success ]]; then
    echo "::error::libmpv-scripts run $run did not succeed ($conclusion)."
    exit 1
  fi
}

if [[ -n "${LIBMPV_SCRIPTS_RUN:-}" ]]; then
  if [[ -n "${LIBMPV_SCRIPTS_TOKEN:-}" ]]; then
    check_run
    exit 0
  fi
  if [[ "${FORK:-}" != true ]]; then
    echo "::error::LIBMPV_SCRIPTS_RUN is set but LIBMPV_SCRIPTS_TOKEN is not: add a fine-grained token with Actions read access on $scripts_repo."
    exit 1
  fi
  echo "::warning::No LIBMPV_SCRIPTS_TOKEN on a fork pull request: the jobs use the pinned libmpv release."
fi
check_release
