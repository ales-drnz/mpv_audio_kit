// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// RecoveryMachine against random sequences of what a core, a server and a
// user do. Whatever comes, an entry that waits has a way forward: a timer, an
// answer of the core that is due, or a user who paused or was told.

import 'dart:math';

import 'package:mpv_audio_kit/src/internals/transport/recovery_effects.dart';
import 'package:mpv_audio_kit/src/internals/transport/recovery_machine.dart';
import 'package:mpv_audio_kit/src/types/state/network_wait.dart';
import 'package:test/test.dart';

enum _Core { opening, playing, read, held, left }

Duration _s(num seconds) => Duration(milliseconds: (seconds * 1000).round());

/// A core with one entry, whose server fails at random.
final class _Sim {
  _Sim(int seed) : _random = Random(seed) {
    m = RecoveryMachine(now: () => _now)..hasResolver = _random.nextBool();
    if (_one(4)) m.giveUpAfter = _pick([null, Duration.zero, _s(20)]);
  }

  static const id = 1;

  final Random _random;
  late final RecoveryMachine m;
  final List<String> log = [];

  DateTime _now = DateTime.utc(2027);
  (DateTime, int)? _timer;
  _Core core = _Core.playing;
  double _at = 5;
  double _cached = 20;
  bool _paused = false;

  /// An attempt the core has not answered.
  bool _asked = false;

  /// That attempt leaves out a segment.
  bool _skips = false;

  /// The reading stopped because the source is gone.
  bool _gone = false;

  bool _one(int of) => _random.nextInt(of) == 0;
  T _pick<T>(List<T> of) => of[_random.nextInt(of.length)];

  void _run(String input, List<RecoveryEffect> effects, {bool user = false}) {
    final sent = effects.where((e) => e is! PublishWait).join(', ');
    log.add('$input -> $sent | ${m.mode?.name} ${m.wait}');
    var attempts = 0;
    for (final effect in effects) {
      switch (effect) {
        case ScheduleAttempt(:final delay, :final token):
          _timer = (_now.add(delay), token);
        case CancelAttempt():
          _timer = null;
        case TryRead() || TryHeld():
          attempts++;
          expect(core, isNot(_Core.opening), reason: 'nothing to read');
          _asked = core != _Core.playing;
          _skips = false;
        case SkipSegment():
          expect(
            core,
            anyOf(_Core.read, _Core.held),
            reason: 'left out where the reading stopped',
          );
          _asked = _skips = true;
        case TryOpen():
          attempts++;
          expect(core == _Core.opening && _asked, isFalse, reason: 'one open');
          core = _Core.opening;
          _asked = true;
          _skips = false;
        case GiveUp():
          _paused = true;
        case SkipEntry():
          expect(_paused, isFalse, reason: 'left while paused');
          expect(effects.whereType<ReportFailure>(), isNotEmpty);
          core = _Core.left;
        case AskAddress() || ReportFailure() || PublishWait():
      }
    }
    expect(attempts, lessThan(2), reason: 'one attempt at a time');
    if (_paused && !user) expect(attempts, 0, reason: 'paused');
    _goesForward();
  }

  // The invariant.
  void _goesForward() {
    if (core == _Core.left || _paused) return;
    if (m.entryId == null) {
      expect(_timer, isNull, reason: 'a timer for nothing');
      expect(core, isNot(_Core.held), reason: 'held, and nothing waits');
      return;
    }
    final due =
        _timer != null ||
        core == _Core.opening && _asked ||
        core == _Core.read && _gone;
    expect(due, isTrue, reason: 'a wait that nothing ends');
  }

  NetworkCause _fails() {
    _gone = _one(2);
    return _gone ? NetworkCause.blocked : _pick(NetworkCause.values);
  }

  Duration get _retryAfter => _one(8) ? _s(10) : Duration.zero;

  void _holds() {
    core = _Core.held;
    _asked = false;
    final cause = _fails();
    _run(
      'held $cause${_gone ? ' gone' : ''}',
      _gone
          ? m.gone(id, at: _s(_at), paused: _paused, canSkip: _one(3))
          : m.held(
              id,
              at: _s(_at),
              paused: _paused,
              cause: cause,
              retryAfter: _retryAfter,
            ),
    );
  }

  void _stopsReading() {
    core = _Core.read;
    _asked = false;
    final cause = _fails();
    _run(
      'read error $cause${_gone ? ' gone' : ''}',
      _gone
          ? m.readGone(id, resumeAt: _s(_cached), paused: _paused)
          : m.readError(
              id,
              resumeAt: _s(_cached),
              paused: _paused,
              cause: cause,
              retryAfter: _retryAfter,
            ),
    );
  }

  void _plays(double seconds) {
    _now = _now.add(_s(seconds));
    _at += seconds;
    _run('plays to $_at', m.progress(id, _s(_at)));
  }

  void step() {
    switch (_random.nextInt(20)) {
      case 0 when !_paused:
        _paused = true;
        _run('pause', m.pause());
      case 1 || 2 when _paused:
        _paused = false;
        _run('play', m.play(), user: true);
      case 3 when _one(3):
        _run('retry', m.retry(), user: true);
      case 4 when _one(2):
        _at = _random.nextInt(60).toDouble();
        // The core makes the seek of a file it has.
        if (core == _Core.read || core == _Core.held) _asked = true;
        _run('seek $_at', m.seek(_s(_at)), user: true);
      case 5:
        _run('wake', m.wake());
      case 6 when m.entryId != null:
        m.moved(id);
      case 10 when _one(2):
        _run('asks to wait', m.asksToWait(id, _s(_random.nextInt(60))));
      case 7 || 8 || 9:
        if (_timer case (final at, final token)) {
          if (at.isAfter(_now)) _now = at;
          // The app slept.
          if (_one(12)) _now = _now.add(_s(_random.nextInt(400)));
          _timer = null;
          _run('timer', m.timer(token));
        }
      default:
        _coreStep();
    }
  }

  void _coreStep() {
    if (_asked && _skips && _one(6)) {
      _asked = false;
      return _one(2)
          ? _run('no skip', m.unskippable(canSkip: _one(3)))
          : _run('skip refused', m.skipRefused(canSkip: _one(3)));
    }
    switch (core) {
      case _Core.playing when !_paused:
        if (!_one(3)) return _plays(_pick([0.1, 1, 5]));
        _cached = _at + _random.nextInt(10);
        _stopsReading();
      case _Core.read when _asked && _one(2):
        if (_one(2)) return _stopsReading();
        core = _Core.playing;
        _asked = false;
        _run('reads on', m.readResumed(id));
        if (_one(2)) _run('cached', m.cached(id, _s(_cached += 3)));
      case _Core.read when !_paused:
        // A loop inside the cache reads again, and stops for another reason.
        if (_one(6)) return _stopsReading();
        if (_at < _cached) return _plays(min(1, _cached - _at));
        if (_one(2)) _run('starved', m.starved(id, true));
        _holds();
      case _Core.held when _asked:
        if (_one(4)) return _holds();
        core = _Core.playing;
        _asked = false;
        _run('released', m.released(id));
      case _Core.opening when _asked:
        _asked = false;
        if (_one(5)) {
          final cause = _pick(NetworkCause.values);
          return _run(
            'open failed $cause',
            m.openFailed(
              id,
              cause,
              paused: _paused,
              canSkip: _one(3),
              retryAfter: _retryAfter,
            ),
          );
        }
        core = _Core.playing;
        _at = max(0, m.resumeAt.inMilliseconds / 1000 - _random.nextInt(2));
        _run('opened at $_at', m.opened(id));
        if (_one(2)) _holds();
      default:
    }
  }
}

void main() {
  test('an entry that waits always has a way forward', () {
    for (var seed = 0; seed < 5000; seed++) {
      final sim = _Sim(seed);
      try {
        for (var n = 0; n < 120 && sim.core != _Core.left; n++) {
          sim.step();
        }
      } on TestFailure catch (e) {
        final last = sim.log.skip(max(0, sim.log.length - 14)).join('\n');
        fail('Seed $seed: ${e.message}\n$last');
      }
    }
  });
}
