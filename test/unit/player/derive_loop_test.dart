// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/player/lifecycle_transitions.dart';
import 'package:test/test.dart';

void main() {
  for (final (file, playlist, loop) in const [
    ('no', 'no', Loop.off),
    ('inf', 'no', Loop.file),
    ('no', 'inf', Loop.playlist),
    // mpv leaves the file only once it loops no more.
    ('inf', 'inf', Loop.file),
    // A count of repeats is a loop, and mpv writes one that ran out as 0.
    ('3', 'no', Loop.file),
    ('no', '3', Loop.playlist),
    ('0', 'inf', Loop.playlist),
    ('0', '0', Loop.off),
    ('', '', Loop.off),
  ]) {
    test('loop-file=$file and loop-playlist=$playlist are $loop', () {
      expect(deriveLoop(loopFile: file, loopPlaylist: playlist), loop);
    });
  }
}
