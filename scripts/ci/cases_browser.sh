#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# The cases of every platform in browsers, in the app that flutter build web
# makes with dart2js: what Firefox and Safari get, and Chrome without --wasm.
# The page is web_app.dart of test_app/integration_test/_helpers/cases, served
# with COOP and COEP by test/web/coi_server.dart, to which it posts its lines.
# Each browser is opened through its WebDriver (scripts/ci/open_browser.py),
# and its lines go to build/cases/<browser>.log for case_report.py. The files
# of the web module in <module dir> are copied to web/ for the build, and taken
# out again after it.
#
#   scripts/ci/cases_browser.sh <module dir> <chrome | firefox | safari>...
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
module="${1:?usage: cases_browser.sh <module dir> <browser>...}"
shift
logs="$root/build/cases"
mkdir -p "$logs"
copied=() pids=()
cleanup() {
  for pid in ${pids[@]+"${pids[@]}"}; do kill "$pid" 2> /dev/null || true; done
  for f in ${copied[@]+"${copied[@]}"}; do rm -f "$root/web/$f"; done
}
trap cleanup EXIT

for f in libmpv.mjs libmpv.wasm mak_webaudio_processor.js; do
  if [[ -e "$root/web/$f" ]]; then
    cmp -s "$module/$f" "$root/web/$f" ||
      { echo "web/$f is not the one of $module: remove it or install that module"; exit 1; }
    continue
  fi
  cp "$module/$f" "$root/web/$f"
  copied+=("$f")
done
(cd "$root/test_app" && flutter pub get > /dev/null &&
  flutter build web --release --no-web-resources-cdn \
    -t integration_test/_helpers/cases/web_app.dart)

for browser in "$@"; do
  log="$logs/$browser.log"
  dart run "$root/test/web/coi_server.dart" "$root/test_app/build/web" > "$log" &
  pids+=($!)
  for _ in $(seq 300); do
    grep -q '^MAK_COI=' "$log" && break
    sleep 0.2
  done
  url="$(sed -n 's/^MAK_COI=//p' "$log")"
  [[ -n "$url" ]] || { echo "coi_server.dart did not start"; exit 1; }
  python3 "$root/scripts/ci/open_browser.py" "$browser" \
    "$url?server=$(sed -n 's/^MAK_WEB_CASES=//p' "$log")" > "$logs/$browser-driver.txt" 2>&1 &
  driver=$!
  pids+=("$driver")
  # 20 minutes; case_report.py tells what a page that stopped left out.
  for _ in $(seq 600); do
    grep -q 'MAK_CASES_END' "$log" && break
    kill -0 "$driver" 2> /dev/null || { echo "$browser is gone:"; tail -5 "$logs/$browser-driver.txt"; break; }
    sleep 2
  done
  # The driver takes the browser with it.
  kill "$driver" 2> /dev/null || true
  wait "$driver" 2> /dev/null || true
  grep -c '^MAK_RESULT MAK_CASE ' "$log" | sed "s/^/$browser, cases that ended: /"
done
