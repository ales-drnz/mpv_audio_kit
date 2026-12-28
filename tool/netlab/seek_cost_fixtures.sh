#!/usr/bin/env bash
# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Writes the tracks of the seek cost bench
# (test/runtime/network/seek_cost_test.dart): ten minutes of pink noise with
# a fixed seed, mono, in the formats a seek reaches in different ways. Then
# run the bench with MAK_SEEK_COST set to the folder:
#
#   bash tool/netlab/seek_cost_fixtures.sh ~/.cache/mak-netlab/seek_cost
#   MAK_SEEK_COST=~/.cache/mak-netlab/seek_cost \
#     flutter test test/runtime/network/seek_cost_test.dart
#
# Needs flac, and the ffmpeg command with libmp3lame, libopus and libvorbis.
set -euo pipefail
d="${1:?usage: seek_cost_fixtures.sh <dir>}"
mkdir -p "$d"
ff() { ffmpeg -nostdin -loglevel error -y "$@"; }
ff -f lavfi -i "anoisesrc=color=pink:amplitude=0.3:sample_rate=44100:duration=600:seed=7" -c:a pcm_s16le "$d/plain.wav"
ff -i "$d/plain.wav" -c:a libmp3lame -b:a 128k "$d/cbr.mp3" &
ff -i "$d/plain.wav" -c:a libmp3lame -q:a 2 "$d/vbr.mp3" &
# The flac command writes both: the frames of ffmpeg change with its version,
# and with them where a seek without a table looks.
flac --silent --force --seekpoint=10s -o "$d/table.flac" "$d/plain.wav" &
flac --silent --force --no-seektable -o "$d/no_table.flac" "$d/plain.wav" &
wait
ff -i "$d/plain.wav" -c:a libopus -b:a 96k "$d/opus.opus" &
ff -i "$d/plain.wav" -c:a libvorbis -q:a 4 "$d/vorbis.ogg" &
ff -i "$d/plain.wav" -c:a aac -b:a 128k "$d/index_last.m4a" &
ff -i "$d/plain.wav" -c:a aac -b:a 128k -f adts "$d/adts.aac" &
wait
ff -i "$d/index_last.m4a" -c copy -movflags +faststart "$d/index_first.m4a"
ff -i "$d/no_table.flac" -c copy "$d/flac.mka"
echo "seek cost tracks written to $d"
