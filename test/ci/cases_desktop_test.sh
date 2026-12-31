#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# scripts/ci/cases_desktop.sh with a flutter written here.
#
#   bash test/ci/cases_desktop_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

pin=lib/src/internals/library/libmpv_release.dart
mkdir -p "$scratch/bin" "$scratch"/kit/{test,test_app,scripts/ci,"$(dirname "$pin")"}
cp "$repo_root/$pin" "$scratch/kit/$pin"
cp "$repo_root"/test/{case_platforms,expected_skips}.tsv "$scratch/kit/test/"
cp "$repo_root"/scripts/ci/{cases_desktop.sh,case_report.py} "$scratch/kit/scripts/ci/"
cat > "$scratch/bin/flutter" <<'F'
#!/usr/bin/env bash
echo "$*" > "$FLUTTER_ARGS"
echo 'MAK_CASES C1,C2'
echo 'MAK_CASE {"id":"C1","name":"one","result":"pass","why":"","ms":1}'
exit "$FLUTTER_EXIT"
F
printf '#!/usr/bin/env bash\nwhile [[ "$1" != flutter ]]; do shift; done\nexec "$@"\n' > "$scratch/bin/xvfb-run"
chmod +x "$scratch"/bin/*
export PATH="$scratch/bin:$PATH" FLUTTER_ARGS="$scratch/args" FLUTTER_EXIT=0
export MAK_KIT=0123456789012345678901234567890123456789

cases() { # platform
  got=0
  (cd "$scratch" && bash kit/scripts/ci/cases_desktop.sh "$1") > "$scratch/log" 2>&1 || got=$?
}
results() { python3 -c "import json,sys;print(*[c['result'] for c in json.load(open(sys.argv[1]))['cases']])" "$scratch/kit/cases-$1.json"; }

cases linux-x64
expect_eq "the device of the platform" yes "$(grep -q -- '-d linux ' "$FLUTTER_ARGS" && echo yes)"
expect_eq "a case that never ended is red" 1 "$got"
expect_eq "the case that ended is in the file" pass "$(results linux-x64)"
sed -i.bak 's/C1,C2/C1/' "$scratch/bin/flutter"
cases macos-arm64
expect_eq "every case ended" 0 "$got"
FLUTTER_EXIT=3 cases macos-arm64
expect_eq "a red run is red" 3 "$got"
expect_eq "and has its file" pass "$(results macos-arm64)"

finish
