// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// What an END_FILE does to the player, as a pure function: the rules run
// without a core and a table pins them (end_file_reducer_test).

import 'package:meta/meta.dart';

import '../../events/player_error.dart' show MpvEndFileReason;
import '../../types/enums/loop.dart';

/// The outcome of one END_FILE: the event of `endFile` is always sent, the
/// rest by these flags.
@internal
final class EndFileOutcome {
  /// See [reduceEndFile].
  const EndFileOutcome({
    required this.reason,
    required this.error,
    required this.intentOff,
    required this.completed,
  });

  /// The reason, typed.
  final MpvEndFileReason reason;

  /// The file failed: an `EndFileError` goes on `errors`.
  final bool error;

  /// The play-pause intent goes off: a failure of the last entry with no
  /// loop leaves mpv idle, and the idle-active round trip may report
  /// nothing.
  final bool intentOff;

  /// `completed` goes up: the last entry ended at its end with no loop,
  /// without the park of keep-open.
  final bool completed;

  @override
  bool operator ==(Object other) =>
      other is EndFileOutcome &&
      other.reason == reason &&
      other.error == error &&
      other.intentOff == intentOff &&
      other.completed == completed;

  @override
  int get hashCode => Object.hash(reason, error, intentOff, completed);

  @override
  String toString() =>
      'EndFileOutcome($reason, error: $error, intentOff: $intentOff, '
      'completed: $completed)';
}

/// An END_FILE with mpv's [reason] and [error] code, for the last entry
/// of the playlist or not ([lastEntry], read by entry id), under [loop].
/// Whatever the outcome, the player also stops playing and buffering.
@internal
EndFileOutcome reduceEndFile({
  required int reason,
  required int error,
  required bool lastEntry,
  required Loop loop,
}) {
  final failed = error < 0;
  final last = lastEntry && loop == Loop.off;
  return EndFileOutcome(
    reason: MpvEndFileReason.fromValue(reason),
    error: failed,
    intentOff: failed && last,
    completed: reason == MpvEndFileReason.eof.value && last,
  );
}
