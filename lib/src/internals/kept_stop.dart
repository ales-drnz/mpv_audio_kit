// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:meta/meta.dart';

/// The entries the player keeps apart from mpv's own playlist state: the
/// one `Player.stop(keepPlaylist: true)` stopped, which the next play
/// starts again, and the one `Player.openAll` keeps playing while it puts
/// the new ones in, which the state's playlist hides. Every change goes
/// through a named call, so the places that change them are few and each
/// says why.
@internal
final class KeptStop {
  int? _stopped;
  int? _retained;
  int? _hiddenAt;

  /// The entry a kept stop holds: the next play starts it again. `null`
  /// once any file starts.
  int? get stopped => _stopped;

  /// The entry [Player.openAll] keeps playing while it puts the new ones
  /// in, until it removes it; `null` outside that call.
  int? get retained => _retained;

  /// Where the playlist the state shows left [retained] out of mpv's, or
  /// `null`: the indices of the state from there on are one less than
  /// mpv's.
  int? get hiddenAt => _hiddenAt;

  /// A stop that keeps the playlist stopped entry [id] (`null`: none
  /// current). A next or previous with no file loaded moves it the same
  /// way.
  void keep(int? id) => _stopped = id;

  /// The kept entry, now taken: a play starts it.
  int? take() {
    final id = _stopped;
    _stopped = null;
    return id;
  }

  /// The kept entry left the playlist: nothing to start again.
  void drop() => _stopped = null;

  /// mpv started a file (START_FILE): a stop no longer holds the core.
  void onStartFile() => _stopped = null;

  /// [Player.openAll] keeps entry [id] (`null`: none) playing. Returns it.
  int? retain(int? id) => _retained = id;

  /// [Player.openAll] removed entry [id], or left it to a later load: it
  /// shows again. Another call's entry stays hidden.
  void release(int? id) {
    if (id == null || _retained != id) return;
    _retained = null;
    _hiddenAt = null;
  }

  /// The playlist the state shows leaves [retained] out at [at] (`null`:
  /// not at all).
  void hide(int? at) => _hiddenAt = at;

  /// mpv's index for the [index] of the state.
  int toCore(int index) {
    final at = _hiddenAt;
    return at != null && index >= at ? index + 1 : index;
  }

  /// The count of the state for mpv's [count].
  int fromCoreCount(int count) =>
      _hiddenAt != null && count > 0 ? count - 1 : count;
}
