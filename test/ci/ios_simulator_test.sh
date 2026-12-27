#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# scripts/ci/ios_simulator.sh against a fake flutter and a fake xcrun: a
# try whose app never attached ends soon and is made again, a test that ran
# and failed is not.
#
#   bash test/ci/ios_simulator_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"

bin="$scratch/bin"
mkdir -p "$bin"
printf '#!/usr/bin/env bash\necho "$*" >> "$FAKE/xcrun"\n' > "$bin/xcrun"
cat > "$bin/flutter" <<'SH'
#!/usr/bin/env bash
name=$(basename "$2" .dart)
echo "$name" >> "$FAKE/tries"
n=$(grep -cx "$name" "$FAKE/tries")
what=$(sed -n "${n}p" "$FAKE/$name" 2> /dev/null)
echo "00:00 +0: loading $2"
echo '[ +99 ms] Waiting for VM Service port to be available...'
[ "$what" = crash ] && touch "$FAKE/reports/Runner-$n.ips"
case $what in never-attached | crash) exec sleep 20 ;; esac
echo '[+1900 ms] VM Service URL on device: http://127.0.0.1:1/'
case ${what:-pass} in
  pass) echo '00:00 +0: a test'; echo '00:01 +1: All tests passed!' ;;
  fail) echo '00:00 +0: a test'; echo '00:01 +0 -1: Some tests failed.'; exit 1 ;;
  vanish) echo '00:00 +0: a test'; touch "$FAKE/reports/Runner-$n.ips"; echo 'No tests ran.'; exit 79 ;;
  none) echo 'No tests ran.'; exit 79 ;;
  slow) echo '00:00 +0: a test'; sleep 4; echo '00:04 +1: All tests passed!' ;;
esac
SH
chmod +x "$bin"/*

simulator() {
  local spec
  FAKE="$(mktemp -d -p "$scratch")"
  export FAKE
  : > "$FAKE/tries"
  : > "$FAKE/xcrun"
  mkdir -p "$FAKE/app/integration_test" "$FAKE/reports"
  touch "$FAKE/reports/Runner-old.ips"
  touch "$FAKE/app/integration_test/a_test.dart" "$FAKE/app/integration_test/b_test.dart"
  for spec in "$@"; do tr , '\n' <<< "${spec#*=}" > "$FAKE/${spec%%=*}"; done
  ${extra:-true}
  exit=0
  (cd "$FAKE/app" && env -u GITHUB_STEP_SUMMARY PATH="$bin:$PATH" UDID=sim MAK_LIBMPV_RELEASE=31 \
    MAK_ATTACH_DEADLINE=1 MAK_ATTACH_GRACE=0.1 MAK_ATTACH_POLL=0.1 MAK_CRASH_POLL=0.1 \
    MAK_CRASH_REPORTS="$FAKE/reports" \
    bash "$repo_root/scripts/ci/ios_simulator.sh" > "$FAKE/log" 2>&1) || exit=$?
}
line() { sed -n "s|^--- integration_test/$1.dart: ||p" "$FAKE/logs/summary.txt"; }
tries() { grep -cx "$1" "$FAKE/tries" || true; }

simulator
expect_eq 'every file runs once' 'pass pass 2' "$(line a_test) $(line b_test) $(wc -l < "$FAKE/tries" | tr -d ' ')"
expect_eq 'green' 0 "$exit"

simulator a_test=never-attached,pass
expect_eq 'never attached: tried again' 'pass 2' "$(line a_test) $(tries a_test)"
expect_eq 'green after it' 0 "$exit"

simulator a_test=crash,pass
expect_eq 'an app that crashed at its launch is a failure' 'fail 1' "$(line a_test) $(tries a_test)"
expect_eq 'its report is kept' 1 "$(find "$FAKE/logs" -name '*.ips' | wc -l | tr -d ' ')"
expect_eq 'red for it' 1 "$exit"

simulator a_test=crash b_test=never-attached,pass
expect_eq 'the crash of one file is not of the next' 'pass 2' "$(line b_test) $(tries b_test)"

simulator a_test=fail,pass
expect_eq 'a test that failed stays a failure' 'fail 1' "$(line a_test) $(tries a_test)"
expect_eq 'the other files still run' pass "$(line b_test)"
expect_eq 'red' 1 "$exit"

expect_eq 'the log of the simulator is kept' 1 "$(find "$FAKE/logs" -name 'a_test.1.sim.log' | wc -l | tr -d ' ')"

simulator a_test=vanish,pass
expect_eq 'an app that vanished with a test running is a failure' 'fail 1' "$(line a_test) $(tries a_test)"
expect_eq 'its report is kept too' 1 "$(find "$FAKE/logs" -name 'a_test.1.*.ips' | wc -l | tr -d ' ')"
expect_eq 'red for that' 1 "$exit"

simulator a_test=none
expect_eq 'a file without tests on iOS is no failure' 'skip 0' "$(line a_test) $exit"

simulator a_test=slow
expect_eq 'a test that runs past the deadline is left alone' 'pass 1' "$(line a_test) $(tries a_test)"

simulator a_test=never-attached,never-attached,never-attached,pass
expect_eq 'three tries spent: the second pass' 'pass (launch-timeout, then re-pass)' "$(line a_test)"
expect_eq 'on a simulator erased' 1 "$(grep -c 'simctl erase sim' "$FAKE/xcrun")"

simulator b_test=never-attached,never-attached,never-attached,fail
expect_eq 'a failure of the second pass is one' 'fail (launch-timeout, then re-pass)' "$(line b_test)"
expect_eq 'red after it' 1 "$exit"

touch_cost() { touch "$FAKE/app/integration_test/a_cost_test.dart"; }
extra=touch_cost simulator
expect_eq 'a measurement is not run, nor counted' '2 0' "$(wc -l < "$FAKE/tries" | tr -d ' ') $(tries a_cost_test)"

MAK_PART=1/2 simulator b_test=fail
expect_eq 'the first part runs its file alone' 'a_test 0' "$(tr '\n' ' ' < "$FAKE/tries")$exit"
MAK_PART=2/2 simulator b_test=fail
expect_eq 'the second part runs the other' 'b_test 1' "$(tr '\n' ' ' < "$FAKE/tries")$exit"
MAK_PART=3/2 simulator
expect_eq 'a part there is not runs nothing, red' '0 1' "$(wc -l < "$FAKE/tries" | tr -d ' ') $exit"

finish
