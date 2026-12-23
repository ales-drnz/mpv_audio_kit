// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';

/// The timer of a pipeline that polls a property of the core, and the
/// guard that keeps its polls from overlapping: under a busy core an async
/// read's reply can land after the next tick has fired, so a poll is
/// skipped while one read is still outstanding.
///
/// Each period calls [_tick], the pipeline's own check of whether to poll,
/// which calls [run] to start the poll itself.
@internal
final class PollLoop {
  /// A loop that calls [_tick] each period and runs [_poll] from [run].
  PollLoop(this._tick, this._poll);

  final void Function() _tick;
  final Future<void> Function() _poll;
  Timer? _timer;
  bool _running = false;
  Duration _period = Duration.zero;
  // While resting: the time of the polls in a row that read nothing new.
  bool _resting = false;
  bool _fresh = false;
  Duration _stale = Duration.zero;

  /// How long a loop that rests reads nothing new before it stops. mpv
  /// hands the output its audio in pieces of up to 100 ms or so, so a poll
  /// or two without news are not the end.
  static const Duration restAfter = Duration(milliseconds: 250);

  /// Whether the timer runs.
  bool get isArmed => _timer != null;

  /// Starts the timer at [period], unless it runs.
  void arm(Duration period) {
    _resting = false;
    if (_timer == null) rearm(period);
  }

  /// Starts the timer at [period] again, from now.
  void rearm(Duration period) {
    _timer?.cancel();
    _period = period;
    _timer = Timer.periodic(period, (_) => _tick());
  }

  /// Stops the timer. A poll in flight completes.
  void disarm() {
    _timer?.cancel();
    _timer = null;
    _resting = false;
  }

  /// Stops the timer once the polls read nothing new ([fresh]) for
  /// [restAfter]. [arm] takes it back.
  void rest() {
    if (_timer == null || _resting) return;
    _resting = true;
    _stale = Duration.zero;
  }

  /// Says that the poll in flight read something new.
  void fresh() => _fresh = true;

  /// Starts one poll, unless the one before is still running.
  void run() {
    if (_running) return;
    _running = true;
    _fresh = false;
    unawaited(_poll().whenComplete(_done));
  }

  void _done() {
    _running = false;
    if (!_resting) return;
    _stale = _fresh ? Duration.zero : _stale + _period;
    if (_stale >= restAfter) disarm();
  }
}
