#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Tests scripts/release.sh on a made-up package with a remote of its own, a
# made-up publish.sh, release gate and pub.dev: a release goes through in
# order, and a step that fails stops it there, with no tag. Nothing leaves
# this machine.
#
#   bash test/ci/release_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
script="$repo_root/scripts/release.sh"
git_q() { git -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export RELEASE_WAIT=0

mkdir "$scratch/fake"
# pub.dev: the versions of the file $state/pub, or no answer without it.
cat > "$scratch/fake/curl" <<'CURL'
#!/usr/bin/env bash
[[ -f "$state/pub" ]] || { echo "curl: (22) 404" >&2; exit 22; }
jq -Rn '{versions: [inputs | {version: .}]}' < "$state/pub"
CURL
chmod +x "$scratch/fake/curl"
export PATH="$scratch/fake:$PATH"

# A package at 1.2.3, two commits after the main of its remote.
new() {
  state="$(mktemp -d -p "$scratch")"
  export state
  pkg="$state/pkg"
  mkdir -p "$pkg"/{scripts,tool/codegen} "$state/libs/.github/ci"
  export LIBMPV_SCRIPTS="$state/libs"
  echo 1.2.2 > "$state/pub"
  : > "$state/log"
  # Fails in the mode named in $state/fails; publishing reaches pub.dev,
  # unless $state/slow says it does not show.
  cat > "$pkg/scripts/publish.sh" <<'PUB'
echo "publish ${1:-now} main=$(git ls-remote origin refs/heads/main | cut -c1-40)" >> "$state/log"
[[ "$(cat "$state/fails" 2> /dev/null)" != "${1:-now}" ]] || exit 1
if [[ -z "${1:-}" && -f "$state/cut" ]]; then echo 1.2.3 >> "$state/pub"; exit 1; fi
[[ -n "${1:-}" || -f "$state/slow" ]] || echo 1.2.3 >> "$state/pub"
PUB
  cat > "$state/libs/.github/ci/release_gate.sh" <<'GATE'
echo "gate $1 $2" >> "$state/log"
[[ ! -f "$state/gate_no" ]] || exit 1
kit="${2:0:8}"
[[ ! -f "$state/gate_old" ]] || kit=main
echo "Complete check of Build $1 on the kit at $kit: green, https://example.com/1"
echo "CI of the kit at ${2:0:8}: green, https://example.com/2"
GATE
  cd "$pkg"
  printf 'name: kit\nversion: 1.2.2\n' > pubspec.yaml
  echo '{"source":{"run":"77"}}' > tool/codegen/libmpv_manifest.json
  git init -q -b main .
  git_q add -A && git_q commit -q -m "1.2.2"
  before="$(git rev-parse HEAD)"
  git init -q --bare "$state/remote.git"
  git remote add origin "$state/remote.git"
  git push -q origin main
  git checkout -q -b wip
  printf 'name: kit\nversion: 1.2.3\n' > pubspec.yaml
  git_q commit -q -am "1.2.3"
  commit="$(git rev-parse HEAD)"
}
run() { # args: sets code and out
  code=0
  out="$(RELEASE_ROOT="$pkg" bash "$script" "$@" 2>&1)" || code=$?
}
says() { tail -n 1 <<<"$out" | grep -qF -- "$1" && echo yes || echo "no: $out"; }
main() { git ls-remote origin refs/heads/main | cut -f1; }
tags() { git ls-remote --tags origin | wc -l | tr -d ' '; }
published() { grep -c '^publish now' "$state/log" || true; }
# Stopped with the reason: main where it says, so many uploads, no tag.
stopped() { # name, reason, main, uploads
  expect_eq "$1: stops" 1 "$code"
  # The last line: a step that goes on would add one of its own.
  expect_eq "$1: the reason" yes "$(says "$2")"
  expect_eq "$1: main" "$3" "$(main)"
  expect_eq "$1: uploads" "$4" "$(published)"
  expect_eq "$1: no tag" 0 "$(tags)"
}

new; run --publish 1.2.3
expect_eq "a release goes through" 0 "$code"
expect_eq "main moved to the commit" "$commit" "$(main)"
expect_eq "the tag is on the commit" "$commit" "$(git ls-remote origin 'refs/tags/v1.2.3^{}' | cut -f1)"
expect_eq "the steps, in order" "publish --check main=$before
publish --dry-run main=$before
gate 77 $commit
publish now main=$commit" "$(cat "$state/log")"
run --tag 1.2.3
expect_eq "--tag again, with the tag in place" "0 1.2.3" "$code $(tail -n 1 "$state/pub")"

new; run --check
expect_eq "--check passes" 0 "$code"
expect_eq "--check leaves main" "$before" "$(main)"
expect_eq "--check publishes nothing" "0 0" "$(published) $(tags)"

new; run --publish 1.2.4
stopped "another version asked" "pubspec.yaml says 1.2.3" "$before" 0
new; echo --check > "$state/fails"; run --publish 1.2.3
stopped "a package not ready" "not ready" "$before" 0
new; echo --dry-run > "$state/fails"; run --publish 1.2.3
stopped "a dry run that fails" "dry run failed" "$before" 0
new; touch "$state/gate_no"; run --publish 1.2.3
stopped "the gate says no" "release gate says no" "$before" 0
new; touch "$state/gate_old"; run --publish 1.2.3
stopped "a gate that does not look at the commit" "did not check" "$before" 0
new; LIBMPV_SCRIPTS="$state/none" run --publish 1.2.3
stopped "no gate to ask" "set LIBMPV_SCRIPTS" "$before" 0
new; echo '{}' > tool/codegen/libmpv_manifest.json; run --publish 1.2.3
stopped "a manifest without its Build" "does not name the Build" "$before" 0

# main went another way: what a merge that fails leaves.
new
git checkout -q main; git_q commit -q --allow-empty -m "elsewhere"; git push -q origin main
other="$(git rev-parse HEAD)"; git checkout -q wip
run --publish 1.2.3
stopped "main has a commit of its own" "cannot move forward" "$other" 0

# The remote refuses the push of main.
new
printf '#!/bin/sh\nexit 1\n' > "$state/remote.git/hooks/pre-receive"
chmod +x "$state/remote.git/hooks/pre-receive"
run --publish 1.2.3
stopped "a push of main refused" "main did not move" "$before" 0

new; echo now > "$state/fails"; run --publish 1.2.3
stopped "an upload that fails" "wait for the CI of main" "$commit" 1
expect_eq "an upload that fails: how to go on" yes "$(says "--publish 1.2.3")"

# pub.dev took the package and the command failed after it.
new; touch "$state/cut"; run --publish 1.2.3
stopped "an upload that fails once it is there" "pub.dev has it: run scripts/release.sh --tag 1.2.3" "$commit" 1
run --tag 1.2.3
expect_eq "--tag finishes it" "0 1" "$code $(( $(tags) > 0 ))"

new; touch "$state/slow"; run --publish 1.2.3
stopped "pub.dev does not show it" "release.sh --tag 1.2.3" "$commit" 1
run --tag 1.2.3
stopped "--tag before pub.dev shows it" "no tag" "$commit" 1
echo 1.2.3 >> "$state/pub"
git_q commit -q --allow-empty -m "after"
run --tag 1.2.3
stopped "--tag from another commit" "not at" "$commit" 1
git checkout -q "$commit"
run --tag 1.2.3
expect_eq "--tag finishes the release" 0 "$code"
expect_eq "on the commit published" "$commit" "$(git ls-remote origin 'refs/tags/v1.2.3^{}' | cut -f1)"

# A tag of that name already here, on another commit.
new; git_q tag -a v1.2.3 "$before" -m old; run --publish 1.2.3
stopped "a tag on another commit" "already on ${before:0:8}" "$commit" 1

run; expect_eq "no mode is a usage error" 2 "$code"
run --publish; expect_eq "no version is a usage error" 2 "$code"

cd "$repo_root"
finish
