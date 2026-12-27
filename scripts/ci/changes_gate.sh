#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# The changes gate of ci.yml: decides whether the tests and the builds have
# anything to check, and writes code=true or code=false to $GITHUB_OUTPUT.
# They are skipped when a complete run already passed on the same content
# with the same libraries: the files that count are the same, byte for byte
# (scripts/ci/fingerprint.sh), whatever the commit, the branch or the names
# the diff gives them.
#
# A complete run leaves an artifact whose name is the fingerprint and the
# libmpv-scripts Build of its libraries, uploaded as it starts. The newest
# run with that name decides: one that is red, cancelled or still going
# means the tests run. Only pushes and runs by hand count, since a pull
# request can come from a fork that writes what it likes. When GitHub cannot
# be asked, they run.
#
# Writes artifact=<that name> too, for the run to upload.
#
# Reads from the environment:
#   SCOPE       "full" to run everything without looking, else "auto"
#   SHA         the commit under test
#   LIBMPV_RUN  the libmpv-scripts Build the jobs bundle, empty for the
#               pinned release, which the Build of its manifest made
#   RUN_ID      this workflow run
#   REPO        owner/name, for the GitHub API (through gh, with GH_TOKEN)
#
#   scripts/ci/changes_gate.sh
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

print="$("$here/fingerprint.sh" "$SHA")"
build="${LIBMPV_RUN:-$(git show "$SHA:tool/codegen/libmpv_manifest.json" | jq -r '.source.run // "none"')}"
name="ci-complete-${print:0:20}-$build"
echo "artifact=$name" >> "$GITHUB_OUTPUT"

# The newest other run that left that artifact: its id and its conclusion.
newest() {
  local id
  id="$(gh api "repos/$REPO/actions/artifacts?name=$name&per_page=100" --jq \
    "[.artifacts[] | select(.expired | not) | .workflow_run.id | select(. != $RUN_ID)] | unique | reverse | .[]")" || return 1
  local run line
  for run in $id; do
    line="$(gh api "repos/$REPO/actions/runs/$run" --jq '"\(.event) \(.conclusion // .status)"')" || return 1
    case "$line" in
      "push "* | "workflow_dispatch "*) echo "$run ${line#* }"; return ;;
    esac
  done
}

code=true
if [[ "${SCOPE:-auto}" == full ]]; then
  echo "::notice::A complete run was asked for: tests and builds run."
elif ! found="$(newest)"; then
  echo "::warning::Could not look up the runs on this content: tests and builds run."
elif [[ -z "$found" ]]; then
  echo "::notice::No complete run on this content yet: tests and builds run."
elif [[ "${found#* }" != success ]]; then
  echo "::notice::The newest complete run on this content is not green (run ${found%% *}, ${found#* }): tests and builds run."
else
  echo "::notice::Run ${found%% *} already passed on this content: tests and builds are skipped."
  code=false
fi
echo "code=$code" >> "$GITHUB_OUTPUT"
