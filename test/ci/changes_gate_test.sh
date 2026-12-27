#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Tests scripts/ci/changes_gate.sh, fingerprint.sh and without_docs.sh on a
# scratch git history, with the fake gh of test/ci/bin.
#
#   bash test/ci/changes_gate_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
gate="$repo_root/scripts/ci/changes_gate.sh"
fingerprint="$repo_root/scripts/ci/fingerprint.sh"

export GIT_AUTHOR_NAME=ci GIT_AUTHOR_EMAIL=ci@example.com
export GIT_COMMITTER_NAME=ci GIT_COMMITTER_EMAIL=ci@example.com
git init -q "$scratch/repo"
cd "$scratch/repo"
mkdir -p .github lib tool/codegen
cp "$repo_root/.github/not-tested.txt" .github/
echo '{"source": {"run": "77"}}' > tool/codegen/libmpv_manifest.json

commit() { # message, then the files it touches
  local message="$1" file
  shift
  for file in "$@"; do
    mkdir -p "$(dirname "$file")"
    echo "$message" >> "$file"
  done
  git add -A
  git commit -q -m "$message"
  git rev-parse HEAD
}

# ── The fingerprint ──────────────────────────────────────────────────────────

c1="$(commit code lib/a.dart README.md doc/keep.md)"
docs="$(commit docs CHANGELOG.md README.md doc/guide.md imgs/a.png tool/diagrams/a.py)"
print="$("$fingerprint" "$c1")"
expect_eq "documents and images keep the fingerprint" "$print" "$("$fingerprint" "$docs")"

# Each of these is a commit on top of the docs, and none may keep it.
other() { # what, command
  git checkout -q --detach "$docs"
  eval "$2"
  local sha
  sha="$(commit "$1")"
  expect_eq "$1: another fingerprint" no \
    "$([[ "$("$fingerprint" "$sha")" == "$print" ]] && echo same || echo no)"
}
other "one byte of lib" 'printf x >> lib/a.dart'
other "a file of lib moved into doc" 'git mv lib/a.dart doc/a.md'
other "a document moved into lib" 'git mv doc/keep.md lib/keep.md'
other "the executable bit alone" 'chmod +x lib/a.dart'
other "a new file nobody listed" 'echo x > NEW.md'
other "a name that only begins like a listed one" 'echo x > README.md.dart'
other "a folder that only begins like a listed one" 'mkdir docs; echo x > docs/a.md'
other "the list itself" 'echo lib/ >> .github/not-tested.txt'

git checkout -q --detach "$c1"
merge="$(git commit-tree -p "$c1" -p "$docs" -m merge "$c1^{tree}")"
expect_eq "a merge with the same files keeps it" "$print" "$("$fingerprint" "$merge")"

# ── The gate ─────────────────────────────────────────────────────────────────

code="$(git checkout -q --detach "$docs"; commit "more code" lib/a.dart)"
# Runs the gate as the changes job does (this run is 500) and prints its
# code output, or how it failed.
gate() { # sha, scope, libmpv run
  local status=0
  : > "$FAKE_GH/output"
  SHA="$1" SCOPE="${2:-auto}" LIBMPV_RUN="${3:-}" RUN_ID=500 REPO=owner/kit \
    GITHUB_OUTPUT="$FAKE_GH/output" "$gate" > "$FAKE_GH/log" 2>&1 || status=$?
  if (( status )); then echo "exit $status"; else sed -n 's/^code=//p' "$FAKE_GH/output"; fi
}
# A complete run on commit $1: its id, its event, its conclusion, its Build.
ran() { # sha, id, event, conclusion, build
  local name conclusion="\"$4\""
  [[ "$4" == null ]] && conclusion=null
  name="ci-complete-$("$fingerprint" "$1" | cut -c1-20)-${5:-77}"
  mkdir -p "$FAKE_GH/artifacts"
  echo "$2" >> "$FAKE_GH/artifacts/$name"
  echo "{\"event\":\"$3\",\"status\":\"in_progress\",\"conclusion\":$conclusion}" > "$FAKE_GH/run/$2.json"
}

new_gh
expect_eq "content never tested runs" true "$(gate "$code")"
expect_eq "and names what it leaves" "artifact=ci-complete-$("$fingerprint" "$code" | cut -c1-20)-77" \
  "$(grep '^artifact=' "$FAKE_GH/output")"

new_gh; ran "$c1" 400 push success
expect_eq "documents on a green run are skipped" false "$(gate "$docs")"
expect_log "and the log names the run" "Run 400 already passed"
expect_eq "the same commit is too" false "$(gate "$c1")"
expect_eq "and a merge with the same files" false "$(gate "$merge")"
expect_eq "code on top of it runs" true "$(gate "$code")"
expect_eq "a complete run asked for runs" true "$(gate "$docs" full)"
expect_eq "the same content on another Build runs" true "$(gate "$docs" auto 78)"

new_gh; ran "$c1" 400 workflow_dispatch success 78
expect_eq "a Build given by hand counts for that Build" false "$(gate "$docs" auto 78)"
expect_eq "and not for the pinned one" true "$(gate "$docs")"

for conclusion in failure cancelled null; do
  new_gh; ran "$c1" 400 push "$conclusion"
  expect_eq "documents on a run that is $conclusion run" true "$(gate "$docs")"
  expect_log "and the log says so" "not green (run 400"
  new_gh; ran "$c1" 400 push success; ran "$docs" 401 push "$conclusion"
  expect_eq "a newer run that is $conclusion wins over a green one" true "$(gate "$docs")"
done
new_gh; ran "$c1" 400 push failure; ran "$c1" 401 push success
expect_eq "a green run after a red one is enough" false "$(gate "$docs")"

new_gh; ran "$c1" 400 pull_request success
expect_eq "a pull request leaves nothing that counts" true "$(gate "$docs")"
new_gh; ran "$c1" 400 push success; ran "$c1" 401 pull_request failure
expect_eq "nor does a red one undo a push" false "$(gate "$docs")"

new_gh; ran "$c1" 500 push success
expect_eq "a run does not count for itself" true "$(gate "$c1")"

new_gh; ran "$c1" 400 push success; touch "$FAKE_GH/down"
expect_eq "everything runs when GitHub cannot be asked" true "$(gate "$docs")"
expect_log "with a warning" "::warning::"

# ── without_docs.sh ──────────────────────────────────────────────────────────

git checkout -q --detach "$docs"
mkdir -p scripts/ci
cp "$repo_root/scripts/ci/without_docs.sh" scripts/ci/
status=0; CI='' bash scripts/ci/without_docs.sh 2> /dev/null || status=$?
expect_eq "nothing is deleted off CI" "2 yes" "$status $([[ -f README.md ]] && echo yes || echo no)"
CI=true bash scripts/ci/without_docs.sh
expect_eq "on CI the documents go and the rest stays" "lib/a.dart tool/codegen/libmpv_manifest.json" \
  "$(git ls-files | while read -r f; do [[ -f "$f" ]] && echo "$f"; done | grep -v '^\.' | tr '\n' ' ' | sed 's/ $//')"

finish
