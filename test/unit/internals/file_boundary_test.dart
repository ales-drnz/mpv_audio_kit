// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:mpv_audio_kit/src/internals/transport/file_boundary.dart';
import 'package:test/test.dart';

/// The three states of `${playback-abort}|${idle-active}|${?path:file}`
/// that mpv's `play_current_file` goes through.
void main() {
  test('a file that plays is past the boundary', () {
    expect(isPastFileBoundary('no|no|file'), isTrue);
  });

  test('idle with no file is past the boundary', () {
    expect(isPastFileBoundary('yes|yes|'), isTrue);
  });

  test('a stop that has not unloaded the file yet is not', () {
    expect(isPastFileBoundary('yes|yes|file'), isFalse);
  });

  test('a load or a jump that has not started the file yet is not', () {
    expect(isPastFileBoundary('yes|no|'), isFalse);
    expect(isPastFileBoundary('yes|no|file'), isFalse);
  });

  test('an expansion it cannot read lets the write go', () {
    expect(isPastFileBoundary(''), isTrue);
    expect(isPastFileBoundary('yes|yes'), isTrue);
  });
}
