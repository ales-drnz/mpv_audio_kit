// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:mpv_audio_kit/mpv_audio_kit.dart' show Loop, MpvEndFileReason;
import 'package:mpv_audio_kit/src/internals/transport/end_file_reducer.dart';
import 'package:test/test.dart';

void main() {
  const eof = 0; // MPV_END_FILE_REASON_EOF
  const stop = 2; // MPV_END_FILE_REASON_STOP
  const failed = 4; // MPV_END_FILE_REASON_ERROR
  const loadingFailed = -13; // MPV_ERROR_LOADING_FAILED

  EndFileOutcome reduce(int reason, int error, bool last, Loop loop) =>
      reduceEndFile(reason: reason, error: error, lastEntry: last, loop: loop);

  // reason, error, last entry, loop -> error, intent off, completed
  final table = <(int, int, bool, Loop, bool, bool, bool)>[
    // The end of the last entry with no loop completes.
    (eof, 0, true, Loop.off, false, false, true),
    // Mid playlist, or with a loop, the next entry or the same follows.
    (eof, 0, false, Loop.off, false, false, false),
    (eof, 0, true, Loop.playlist, false, false, false),
    (eof, 0, true, Loop.file, false, false, false),
    // A stop never completes.
    (stop, 0, true, Loop.off, false, false, false),
    // A failure is an error; on the last entry with no loop the intent
    // goes off.
    (failed, loadingFailed, true, Loop.off, true, true, false),
    (failed, loadingFailed, false, Loop.off, true, false, false),
    (failed, loadingFailed, true, Loop.playlist, true, false, false),
    // An error code with the reason eof still is an error, and the end
    // completes.
    (eof, loadingFailed, true, Loop.off, true, true, true),
  ];

  for (final (reason, error, last, loop, isError, intentOff, completed)
      in table) {
    test('reason $reason, error $error, last $last, $loop', () {
      expect(
        reduce(reason, error, last, loop),
        EndFileOutcome(
          reason: MpvEndFileReason.fromValue(reason),
          error: isError,
          intentOff: intentOff,
          completed: completed,
        ),
      );
    });
  }

  test('the reason is typed', () {
    expect(reduce(stop, 0, false, Loop.off).reason, MpvEndFileReason.stop);
    expect(reduce(failed, -1, false, Loop.off).reason, MpvEndFileReason.error);
  });
}
