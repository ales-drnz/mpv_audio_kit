#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# apt-get update and install of the packages given, with a bound on each
# try. A mirror of the runner's cloud that stops answering held apt-get
# update for 39 minutes, until the job's timeout (Test (Flutter floor) of
# CI 46253743584, us-west-2.ec2.archive.ubuntu.com): each connection now
# gives up after 30 s, the first try after MAK_APT_FIRST_SECONDS (120), the
# two after it after MAK_APT_TRY_SECONDS (300). After the first the mirror
# of the cloud is left out: apt goes to the next of its list only when a
# mirror fails, not when it is slow.
#
#   scripts/ci/apt_install.sh pulseaudio pulseaudio-utils
set -uo pipefail

opts=(-o Acquire::Retries=3 -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30)
mirrors="${MAK_APT_MIRRORS:-/etc/apt/apt-mirrors.txt}"
apt="${MAK_APT_GET:-sudo apt-get}"
apt_dpkg="${MAK_DPKG:-sudo dpkg}"

try() { # what, command...
  local what=$1 n limit="${MAK_APT_FIRST_SECONDS:-120}"
  shift
  for n in 1 2 3; do
    # An install that the timeout cut leaves dpkg half done.
    [ "$n" -gt 1 ] && [ "$what" = install ] && timeout "$limit" $apt_dpkg --configure -a
    if timeout "$limit" "$@"; then return 0; fi
    echo "::warning::apt-get $what failed or ran past $limit s (try $n of 3)"
    limit="${MAK_APT_TRY_SECONDS:-300}"
    # The first of the list, when it is not the only one.
    if grep -qsE 'priority:1$' "$mirrors" && grep -qvE 'priority:1$|^#|^$' "$mirrors"; then
      ${MAK_SUDO-sudo} sed -i '/priority:1$/d' "$mirrors"
      echo "The mirror of the cloud is left out from here on."
    fi
    sleep $((n * ${MAK_APT_PAUSE:-10}))
  done
  echo "::error::apt-get $what failed three times"
  return 1
}

try update $apt "${opts[@]}" update || exit 1
try install $apt "${opts[@]}" install -y "$@" || exit 1
