// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
part of 'player.dart';

/// The end of a [Player.stop]: mpv answers the command as it starts to
/// unload the file, and tells END_FILE and the loss of the path and of the
/// duration some ms later. The calls wait here until the state has all
/// three, or has no reason to get them any more.
final class _Unload {
  _Unload(this._player);

  final _PlayerBase _player;

  /// How long mpv may take. Its answer came already, so what is left is the
  /// end of the demuxer and of the output: past this the core is stuck, and
  /// the call ends with a warning on [PlayerStream.internalLog].
  static const Duration _bound = Duration(seconds: 2);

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
    _deadline = Timer(_bound, () {
      _player._internalLog(
        'stop(): mpv has not unloaded the file after $_bound',
        level: LogLevel.warn,
      );
      end();
    });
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
  // itself. Without them it is over when mpv plays no file and the state
  // shows none: at once on an idle core, which sends no END_FILE.
  bool get _over {
    final state = _player._state;
    return _player._disposed ||
        _player._transport.loadsInFlight != 0 ||
        _player._entries.starts != _starts ||
        _player._hooks.holdsCore ||
        (_player._entries.playingId == null &&
            state.playback.duration == Duration.zero &&
            state.file.path.isEmpty);
  }
}
