// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
part of 'player.dart';

/// The end of a [Player.stop]: mpv answers the command as it starts to
/// unload the file, and tells END_FILE and the loss of its values some ms
/// later. The calls wait here until the state has nothing of the file, or
/// has no reason to lose it any more.
final class _Unload {
  _Unload(this._player);

  final _PlayerBase _player;

  /// How long the wait may take. mpv takes some ms: past this its output or
  /// its source is slow to close, and the call ends with the file still in
  /// the state.
  static const Duration _bound = Duration(milliseconds: 500);

  Completer<void>? _waiting;
  Timer? _deadline;
  int _starts = 0;

  /// Waits for the file of a stop that mpv answered after [starts] files had
  /// started. Two stops of the same file wait together.
  Future<void> wait(int starts) {
    // The next file started already: the one stopped is gone.
    if (_player._entries.starts != starts) return Future.value();
    final waiting = _waiting;
    if (waiting != null) return waiting.future;
    _starts = starts;
    if (_over) return Future.value();
    _deadline = Timer(_bound, end);
    return (_waiting = Completer<void>()).future;
  }

  /// Something changed: an event of the core, a load, the dispose.
  void check() {
    if (_waiting != null && _over) end();
  }

  /// Ends the wait, whatever the state shows.
  void end() {
    _deadline?.cancel();
    _deadline = null;
    _waiting?.complete();
    _waiting = null;
  }

  // A newer load has the state from now on, and mpv unloads nothing while a
  // hook holds it: a slow source resolver, or a handler that awaits the stop
  // itself.
  bool get _over =>
      _player._disposed ||
      _player._transport.loadsInFlight != 0 ||
      _player._entries.starts != _starts ||
      _player._hooks.holdsCore ||
      (_player._entries.playingId == null && _cleared);

  // Whether the state has nothing of a file: all but what the app sets and
  // the play state is as in a new player. `audio-pts` is left out: mpv does
  // not always tell its loss.
  bool get _cleared {
    final PlayerState(:file, :playback) = _player._state;
    return file == const FileState() &&
        playback ==
            const PlaybackState().copyWith(
              playlist: playback.playlist,
              playing: playback.playing,
              playWhenReady: playback.playWhenReady,
              completed: playback.completed,
              loop: playback.loop,
              shuffle: playback.shuffle,
              abLoopA: playback.abLoopA,
              abLoopB: playback.abLoopB,
              abLoopCount: playback.abLoopCount,
              remainingAbLoops: playback.remainingAbLoops,
              audioPts: playback.audioPts,
            );
  }
}
