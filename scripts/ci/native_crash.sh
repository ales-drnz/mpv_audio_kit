#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Keeps what a test process that crashes in native code leaves, and prints
# it. A crash in libmpv or FFmpeg kills flutter_tester after its test has
# passed, and flutter test only says the shell subprocess crashed.
#
#   scripts/ci/native_crash.sh setup
#   scripts/ci/native_crash.sh collect <executable>
#
# setup, on Linux: core files go to $MAK_CORE_DIR. The test step still
# runs `ulimit -c unlimited` in its own shell, since a limit does not
# outlive the step. On Windows: Windows Error Reporting writes a full dump
# of any crashed process to $MAK_CORE_DIR (LocalDumps).
# collect, on Linux: the shared libraries and the backtrace of every thread
# of each core, read with gdb against <executable> (installed when
# missing). On Windows: the list of the dumps, which the workflow uploads.
# No core or dump is not an error.
#
# Environment: MAK_CORE_DIR (default /tmp/cores, or C:\cores in the Git
# Bash of Windows), MAK_OS (default from uname), and for the tests
# MAK_SUDO, MAK_GDB, MAK_REG and MAK_APT.
set -euo pipefail

os="${MAK_OS:-$(uname -s)}"
case "$os" in
  Linux) dir="${MAK_CORE_DIR:-/tmp/cores}" ;;
  MINGW* | MSYS* | CYGWIN* | Windows) os=Windows; dir="${MAK_CORE_DIR:-C:\\cores}" ;;
  *) echo "native_crash.sh: nothing to do on $os"; exit 0 ;;
esac
sudo_cmd="${MAK_SUDO-sudo}"
gdb_cmd="${MAK_GDB:-gdb}"
reg_cmd="${MAK_REG:-reg}"
apt_cmd="${MAK_APT:-scripts/ci/apt_install.sh}"
key='HKLM\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps'

case "${1:-}" in
  setup)
    if [[ "$os" == Linux ]]; then
      mkdir -p "$dir"
      $sudo_cmd sysctl -w "kernel.core_pattern=$dir/core.%p"
    else
      mkdir -p "$(cygpath -u "$dir" 2>/dev/null || echo "$dir")"
      # MSYS2_ARG_CONV_EXCL: Git Bash would turn the /v switches into paths.
      MSYS2_ARG_CONV_EXCL='*' "$reg_cmd" add "$key" /v DumpFolder /t REG_EXPAND_SZ /d "$dir" /f
      MSYS2_ARG_CONV_EXCL='*' "$reg_cmd" add "$key" /v DumpType /t REG_DWORD /d 2 /f
      MSYS2_ARG_CONV_EXCL='*' "$reg_cmd" add "$key" /v DumpCount /t REG_DWORD /d 10 /f
    fi
    echo "native crashes kept in $dir"
    ;;
  collect)
    exe="${2:?usage: native_crash.sh collect <executable>}"
    shopt -s nullglob
    if [[ "$os" == Linux ]]; then
      cores=("$dir"/core.*)
      if (( ${#cores[@]} == 0 )); then echo "no core dumps"; exit 0; fi
      command -v "$gdb_cmd" >/dev/null || "$apt_cmd" gdb
      for core in "${cores[@]}"; do
        echo "::group::$core"
        "$gdb_cmd" -batch -ex 'info sharedlibrary' -ex 'thread apply all bt 25' "$exe" "$core" 2>&1 |
          grep -v '^\[New LWP' || true
        echo "::endgroup::"
      done
    else
      dumps=("$(cygpath -u "$dir" 2>/dev/null || echo "$dir")"/*.dmp)
      if (( ${#dumps[@]} == 0 )); then echo "no crash dumps"; exit 0; fi
      printf 'crash dump: %s\n' "${dumps[@]}"
    fi
    ;;
  *)
    echo "usage: native_crash.sh setup | collect <executable>" >&2
    exit 2
    ;;
esac
