#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# build_ready.sh <run id>: whether the libraries of a libmpv-scripts Build
# can be tested. They can when the Build is green, and while its checks go
# on once its job Collect release is done: the release is whole from there,
# and the checks of the Build run beside ours. The release gate of
# libmpv-scripts still wants both green. A Build that ended any other way,
# or has not come that far in its latest attempt, is refused.
#
# The one answer for the preflight of ci.yml and for the jobs
# (.github/actions/libmpv-from-run). GH_TOKEN reads Actions on
# libmpv-scripts. Ends with 1 for a Build it refuses, and with 2, and what
# gh said, when GitHub gave no answer.
set -euo pipefail
run="$1" runs=repos/ales-drnz/libmpv-scripts/actions/runs

line="$(gh api "$runs/$run" --jq '"\(.head_sha) \(.head_branch) \(.conclusion)"')" || exit 2
# jq.exe on Windows ends its lines with CRLF.
read -r sha branch conclusion <<<"${line%$'\r'}"
if [[ "$conclusion" != null ]]; then
  echo "libmpv-scripts run $run: $branch at $sha, $conclusion"
  [[ "$conclusion" == success ]] && exit 0
  echo "::error::libmpv-scripts run $run did not succeed ($conclusion)."
  exit 1
fi
collect="$(gh api "$runs/$run/jobs?filter=latest&per_page=100" \
  --jq '.jobs[] | select(.name == "Collect release") | .conclusion')" || exit 2
echo "libmpv-scripts run $run: $branch at $sha, still going"
if [[ "${collect%$'\r'}" != success ]]; then
  echo "::error::libmpv-scripts run $run has no finished Collect release: its libraries are not whole yet."
  exit 1
fi
