#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Writes the fixtures of the network lab (test/runtime/network/netlab_test.dart
# and netlab_matrix_test.dart): 60 s of pink noise with a fixed seed, in nine
# formats. Then run the lab with MAK_NETLAB set to the folder:
#
#   bash tool/netlab/fixtures.sh ~/.cache/mak-netlab/fixtures
#   MAK_NETLAB=~/.cache/mak-netlab/fixtures flutter test test/runtime/network/netlab_test.dart
#
# Needs the ffmpeg command with libmp3lame, libopus and libvorbis.
set -euo pipefail
d="${1:?usage: fixtures.sh <dir>}"
mkdir -p "$d"
ff() { ffmpeg -nostdin -loglevel error -y "$@"; }
ff -f lavfi -i "anoisesrc=color=pink:amplitude=0.5:sample_rate=44100:duration=60:seed=7" -ac 2 -c:a flac "$d/n.flac"
ff -i "$d/n.flac" -c:a libmp3lame -b:a 192k "$d/n.mp3"
ff -i "$d/n.flac" -c:a libopus -b:a 128k "$d/n.opus"
ff -i "$d/n.flac" -c:a aac -b:a 192k -movflags +faststart "$d/n.m4a"
ff -i "$d/n.flac" -c:a aac -b:a 192k -movflags +frag_keyframe+empty_moov "$d/n_frag.m4a"
ff -i "$d/n.flac" -c:a aac -b:a 192k -f adts "$d/n.aac"
ff -i "$d/n.flac" -c:a copy "$d/n.mka"
ff -i "$d/n.flac" -c:a libopus -b:a 128k "$d/n.webm"
ff -i "$d/n.flac" -c:a libvorbis -q:a 5 "$d/n.ogg"
ff -i "$d/n.flac" -c:a pcm_s16le "$d/n.wav"
echo "fixtures written to $d"
