// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:meta/meta.dart';

import '../types/enums/loop.dart';
import 'player_state.dart';

/// Result of a lifecycle transition, used by [computeLifecycle].
///
/// The three `*DidChange` flags tell the caller which of the three
/// observable lifecycle reactives (playing, buffering, completed) needs
/// to be fed an `update()`. Splitting the diff out of the dispatch site
/// keeps `state.copyWith(...)` and `controller.add(...)` from drifting
/// out of sync: they share one decision point and one set of flags.
@internal
class LifecycleResult {
  const LifecycleResult({
    required this.newState,
    required this.playingDidChange,
    required this.bufferingDidChange,
    required this.completedDidChange,
  });

  final PlayerState newState;
  final bool playingDidChange;
  final bool bufferingDidChange;
  final bool completedDidChange;
}

/// Pure-function core of the lifecycle update used on file boundaries.
/// Given the previous [PlayerState] and any subset of `playing`,
/// `buffering` and `completed` overrides, returns the new state plus a
/// per-field "did-change" flag the caller pushes to the corresponding
/// broadcast reactives. A `completed` written also writes how the entry
/// ended, [readError] and [skippedSegments], which belong to a completed
/// entry only: a `false` clears them.
@internal
LifecycleResult computeLifecycle({
  required PlayerState prev,
  bool? playing,
  bool? buffering,
  bool? completed,
  bool? readError,
  int? skippedSegments,
}) {
  var next = prev;
  if (playing != null) next = next.copyWith(playing: playing);
  if (buffering != null) next = next.copyWith(buffering: buffering);
  if (completed != null) {
    next = next.copyWith(
      completed: completed,
      readError: completed ? readError : null,
      skippedSegments: completed ? skippedSegments : null,
    );
  }
  return LifecycleResult(
    newState: next,
    playingDidChange: playing != null && prev.playback.playing != playing,
    bufferingDidChange:
        buffering != null && prev.network.buffering != buffering,
    completedDidChange:
        completed != null && prev.playback.completed != completed,
  );
}

/// The [Loop] mpv's two loop properties make: `loop-file` wins, as in mpv,
/// which goes on to the next entry only once the file loops no more. Each
/// takes `inf`, `no` or a count of repeats, and any count over 0 is a loop.
@internal
Loop deriveLoop({required String loopFile, required String loopPlaylist}) {
  bool loops(String v) => v == 'inf' || (int.tryParse(v) ?? 0) > 0;

  if (loops(loopFile)) return Loop.file;
  return loops(loopPlaylist) ? Loop.playlist : Loop.off;
}
