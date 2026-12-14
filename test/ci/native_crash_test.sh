#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Tests scripts/ci/native_crash.sh with fake sudo, gdb, reg and apt.
#
#   bash test/ci/native_crash_test.sh
set -euo pipefail
source "$(dirname "$0")/harness.sh"
script="$repo_root/scripts/ci/native_crash.sh"

log="$scratch/log"
for tool in sudo gdb reg apt; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\n' "$tool" "$log" > "$scratch/$tool"
  chmod +x "$scratch/$tool"
done

run() { # os arguments...
  local os="$1"; shift
  : > "$log"
  status=0
  out="$(MAK_OS="$os" MAK_CORE_DIR="$scratch/cores" MAK_SUDO="$scratch/sudo" \
    MAK_GDB="$scratch/gdb" MAK_REG="$scratch/reg" MAK_APT="$scratch/apt" \
    bash "$script" "$@" 2>&1)" || status=$?
}

run Linux setup
expect_eq "linux setup: exit 0" 0 "$status"
expect_eq "linux setup: cores go to the dir" \
  "sudo sysctl -w kernel.core_pattern=$scratch/cores/core.%p" "$(cat "$log")"
expect_eq "linux setup: the dir exists" yes "$([[ -d "$scratch/cores" ]] && echo yes)"

run Linux collect /bin/tester
expect_eq "linux collect, no core: exit 0" 0 "$status"
expect_eq "linux collect, no core: said so" "no core dumps" "$out"
expect_eq "linux collect, no core: gdb not run" "" "$(cat "$log")"

touch "$scratch/cores/core.11" "$scratch/cores/core.12"
run Linux collect /bin/tester
expect_eq "linux collect: exit 0" 0 "$status"
expect_eq "linux collect: gdb on each core against the executable" 2 \
  "$(grep -c "^gdb -batch -ex info sharedlibrary -ex thread apply all bt 25 /bin/tester $scratch/cores/core.1[12]$" "$log")"
expect_eq "linux collect: one group per core" 2 "$(grep -c '^::group::' <<<"$out")"

run MINGW64_NT-10.0 setup
expect_eq "windows setup: exit 0" 0 "$status"
expect_eq "windows setup: full dumps (type 2) in the dir" 1 \
  "$(grep -c "LocalDumps /v DumpFolder /t REG_EXPAND_SZ /d $scratch/cores /f" "$log")"
expect_eq "windows setup: dump type full" 1 "$(grep -c '/v DumpType /t REG_DWORD /d 2 /f' "$log")"

rm -f "$scratch/cores"/*
run MINGW64_NT-10.0 collect tester.exe
expect_eq "windows collect, no dump: exit 0" 0 "$status"
expect_eq "windows collect, no dump: said so" "no crash dumps" "$out"
touch "$scratch/cores/flutter_tester.exe.1234.dmp"
run MINGW64_NT-10.0 collect tester.exe
expect_eq "windows collect: the dump listed" \
  "crash dump: $scratch/cores/flutter_tester.exe.1234.dmp" "$out"

run Darwin setup
expect_eq "macos: nothing to do, exit 0" 0 "$status"

run Linux bogus
expect_eq "unknown command: exit 2" 2 "$status"

finish
