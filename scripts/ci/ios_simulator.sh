#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Runs the integration tests of an app on the booted iOS simulator, one file
# at a time, from the app's directory: for .github/workflows/devices.yml and
# for libmpv-scripts' check of the kit, which runs it from the kit it checks
# out. UDID is the simulator, MAK_LIBMPV_RELEASE the release of the libmpv
# under test. The logs and summary.txt go to ../logs.
#
# Each file gets 10 minutes and its full verbose output in logs/. A try
# whose app never attaches ends a minute after the launch (attach_wait), and
# one that ends before any test started is made again, twice at most. A test
# that fails, a timeout once tests are running, or a crash of the app before
# them, fails the job. Every try that is not green leaves the log of the
# simulator and the crash reports of the app in logs/. A file
# that never started in three tries gets a second pass on a simulator
# erased and booted again; still nothing, it is infrastructure, not a
# result: a line of the summary, which the Summary job of both workflows
# does not take for green.
#
# The part that runs cases_test.dart leaves cases-ios-sim.json, the file of
# the release gate, in ../logs too (case_report.py).
#
# MAK_PART=1/2 runs the first of two parts, every other file: two jobs then
# share the files.
#
#   bash ../kit/scripts/ci/ios_simulator.sh
set -e -o pipefail
: "${UDID:?the simulator}" "${MAK_LIBMPV_RELEASE:?the release of the libmpv under test}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p ../logs
failed=()
infra=()
# The app launched and flutter test waits for its VM Service: in a
# try that works the URL is in the log 2 to 7 s later, after a
# build of up to 2 minutes. When it is not, the app is up and says so
# in the log of the simulator, but flutter test began to read that log
# too late, and waits for ever: 4 launches of 31 in two checks of
# libmpv-scripts, the slow ones, at 10 minutes each. The try ends
# MAK_ATTACH_DEADLINE (60) s after the wait began, the build not
# counted: noattach.
attach_wait() { # file, log, pid of flutter test
  local since=''
  noattach=0
  while kill -0 "$3" 2> /dev/null; do
    if [ -z "$since" ] && grep -q 'Waiting for VM Service port' "$2"; then
      since=$SECONDS
    fi
    if [ -n "$since" ] && ! grep -q 'VM Service URL on device' "$2" &&
      [ $((SECONDS - since)) -ge "${MAK_ATTACH_DEADLINE:-60}" ]; then
      echo "::warning::$1: no VM Service ${MAK_ATTACH_DEADLINE:-60} s after the launch: ending the try"
      noattach=1
      kill -INT "$3" 2> /dev/null
      sleep "${MAK_ATTACH_GRACE:-20}"
      kill -KILL "$3" 2> /dev/null || true
      return
    fi
    sleep "${MAK_ATTACH_POLL:-3}"
  done
}
# The crash reports of the app that are newer than $1. macOS writes the ones
# of a simulator's process with its own.
crash_reports() {
  find "${MAK_CRASH_REPORTS:-$HOME/Library/Logs/DiagnosticReports}" \
    -name 'Runner*.ips' -newer "$1" 2> /dev/null || true
}
# What a try that was not green leaves, before the app is ended: the log of
# the simulator and the crash reports, which macOS writes some seconds after
# the crash. Sets crash.
keep_evidence() { # the logs' path, without its end
  local n
  xcrun simctl spawn "$UDID" log show --last 12m --style compact --predicate 'process == "Runner"' > "$1.sim.log" 2>&1 || true
  crash=
  for n in 1 2 3 4 5; do
    crash=$(crash_reports ../logs/.began)
    [ -z "$crash" ] || break
    sleep "${MAK_CRASH_POLL:-3}"
  done
  [ -n "$crash" ] || return 0
  while read -r report; do cp "$report" "$1.$(basename "$report")"; done <<< "$crash"
  echo "::warning::the app crashed: $(basename "$1").*.ips in the logs"
}
# Whether a test began: a progress line past the loading of the file.
tests_ran() { grep -E '[0-9]+:[0-9]+ \+[0-9]+[^:]*: ' "$1" | grep -qv ': loading '; }
# One file, three tries at most: sets result.
run_file() { # file, tag of its logs
  local f=$1 tag=$2 name attempt log rc crash limit=600
  name=$(basename "$f" .dart)
  # Every case of every platform is in this one.
  [ "$name" = cases_test ] && limit=1200
  result=fail
  for attempt in 1 2 3; do
    log="../logs/$name.$attempt$tag.log"
    echo "=== $f attempt $attempt$tag $(date -u +%T)"
    touch ../logs/.began
    set +e
    perl -e 'alarm shift; exec @ARGV' $limit flutter test "$f" -d "$UDID" -r expanded -v \
      --dart-define=MAK_PLATFORM=ios-sim --dart-define=MAK_CI=true --dart-define=MAK_LIBMPV_RELEASE="$MAK_LIBMPV_RELEASE" > "$log" 2>&1 &
    pid=$!
    attach_wait "$f" "$log" "$pid"
    wait "$pid"
    rc=$?
    # Ended for an app that never attached: the timeout of a try
    # that started no test (below).
    [ "$noattach" = 1 ] && rc=142
    set -e
    grep -E '[0-9]+:[0-9]+ \+|All tests passed|Some tests failed|No tests ran' "$log" | tail -40 || true
    if [ $rc -eq 0 ]; then result=pass; break; fi
    # 79 is flutter's "no tests found": a file whose tests all
    # return early off its platform. An app that vanishes with a test
    # running ends with 79 too, and that is a failure.
    if [ $rc -eq 79 ] && grep -q 'No tests ran' "$log" && ! tests_ran "$log"; then
      echo "::notice::$f has no tests on iOS"; result=skip; break
    fi
    keep_evidence "../logs/$name.$attempt$tag"
    xcrun simctl terminate "$UDID" com.example.freshapp >/dev/null 2>&1 || true
    xcrun simctl uninstall "$UDID" com.example.freshapp >/dev/null 2>&1 || true
    if [ $rc -eq 142 ]; then
      if tests_ran "$log"; then
        echo "::error::$f timed out with tests running"; result=fail; break
      fi
      # An app that crashed never attaches either, and that is a result.
      if [ -n "$crash" ]; then
        echo "::error::$f: the app crashed before its tests started"; result=fail; break
      fi
      echo "::warning::$f timed out before any test started (attempt $attempt)"
      result=launch-timeout
      continue
    fi
    echo "::error::$f failed (exit $rc)"; tail -60 "$log"; result=fail; break
  done
}
part=${MAK_PART:-1/1}
if ! [[ $part =~ ^([1-9])/([1-9])$ ]] || [ "${BASH_REMATCH[1]}" -gt "${BASH_REMATCH[2]}" ]; then
  echo "::error::MAK_PART is $part, not N/M"; exit 1
fi
part=${BASH_REMATCH[1]} parts=${BASH_REMATCH[2]}
n=0
for f in integration_test/*_test.dart; do
  # Measurements, run by hand on a device: smoke_test checks what they play.
  case $f in *_cost_test.dart) continue ;; esac
  n=$((n + 1))
  [ $(((n - 1) % parts + 1)) -eq "$part" ] || continue
  run_file "$f" ''
  echo "--- $f: $result" | tee -a ../logs/summary.txt
  case $result in
    pass | skip) ;;
    launch-timeout) infra+=("$f") ;;
    *) failed+=("$f") ;;
  esac
done
# The files that never started get one more pass on a simulator
# erased and booted again; a file that ran keeps its result. The
# summary line says both: "pass (launch-timeout, then re-pass)",
# or launch-timeout as it was, which the Summary job fails on.
if [ ${#infra[@]} -gt 0 ]; then
  echo "=== a second pass for ${#infra[@]} file(s) that never started"
  first=("${infra[@]}")
  infra=()
  xcrun simctl shutdown "$UDID" || true
  xcrun simctl erase "$UDID"
  xcrun simctl boot "$UDID"
  xcrun simctl bootstatus "$UDID" -b
  for f in "${first[@]}"; do
    run_file "$f" .repass
    case $result in
      launch-timeout)
        infra+=("$f")
        echo "::warning::$f never started on the simulator, twice: infrastructure, not a test result. Run it again before a release."
        ;;
      *)
        python3 - "../logs/summary.txt" "$f" "$result" <<'PY'
import sys
path, name, result = sys.argv[1:]
lines = open(path).read().splitlines()
lines = [f'--- {name}: {result} (launch-timeout, then re-pass)' if l == f'--- {name}: launch-timeout' else l for l in lines]
open(path, 'w').write('\n'.join(lines) + '\n')
PY
        [ "$result" = fail ] && failed+=("$f")
        ;;
    esac
  done
fi
if grep -q '/cases_test.dart: ' ../logs/summary.txt; then
  # The last try counts.
  # shellcheck disable=SC2012
  (cd ../logs && ls -tr cases_test.*.log | grep -v '\.sim\.log$' |
    xargs python3 "$here/case_report.py" ios-sim) || failed+=('the cases')
fi
{
  echo "### iOS simulator"
  echo
  echo "| file | outcome |"
  echo "|---|---|"
  sed -n 's/^--- \(.*\): \(.*\)$/| \1 | \2 |/p' ../logs/summary.txt
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
if [ ${#infra[@]} -gt 0 ]; then printf 'NEVER STARTED: %s\n' "${infra[@]}"; fi
if [ ${#failed[@]} -gt 0 ]; then printf 'FAILED: %s\n' "${failed[@]}"; exit 1; fi
