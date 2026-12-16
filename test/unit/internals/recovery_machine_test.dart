// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// RecoveryMachine, the recovery of an entry from a network error, driven
// by hand with a clock the test moves: the delays, the silent first
// error, the failures, the give-up, pause and play, the user's seek, the
// way out through the playback.

import 'package:mpv_audio_kit/src/internals/recovery_machine.dart';
import 'package:mpv_audio_kit/src/types/state/network_wait.dart';
import 'package:test/test.dart';

/// A machine with a clock the test moves, and the timer it asked for.
final class _Rig {
  _Rig() {
    m = RecoveryMachine(now: () => clock);
  }

  late final RecoveryMachine m;
  DateTime clock = DateTime.utc(2026, 12, 16);
  ScheduleAttempt? timer;
  final List<RecoveryEffect> all = [];

  /// Runs [effects] as the player would: keeps the timer, and returns the
  /// effects but the timer and the state.
  List<RecoveryEffect> run(List<RecoveryEffect> effects) {
    all.addAll(effects);
    for (final e in effects) {
      if (e is ScheduleAttempt) timer = e;
      if (e is CancelAttempt) timer = null;
    }
    return effects
        .where(
          (e) =>
              e is! ScheduleAttempt && e is! CancelAttempt && e is! PublishWait,
        )
        .toList();
  }

  /// Moves the clock to the timer and fires it.
  List<RecoveryEffect> fire() {
    final t = timer;
    if (t == null) throw StateError('no timer');
    timer = null;
    clock = clock.add(t.delay);
    return run(m.timer(t.token));
  }

  Duration? get delay => timer?.delay;
}

const _s = Duration(seconds: 1);

void main() {
  group('a hold where the reading stopped', () {
    test('waits 1 s, seeks there, and ends once the playback passes it', () {
      final r = _Rig();
      expect(r.run(r.m.held(7, at: _s * 20)), isEmpty, reason: 'silent');
      expect(r.delay, _s);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.m.wait.attempt, 0);
      expect(r.m.wait.cause, NetworkCause.network);
      expect(r.m.wait.nextRetryAt, r.clock.add(_s));

      expect(r.fire(), [TryHeld.effect]);
      expect(r.m.wait.attempt, 1);
      expect(r.timer, isNull, reason: 'the core answers a seek');
      expect(r.run(r.m.released(7)), isEmpty);
      expect(r.run(r.m.progress(7, _s * 19)), isEmpty);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.run(r.m.progress(7, _s * 21)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
    });

    test('a failed attempt reports it and waits longer each time', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      final delays = <Duration?>[];
      for (var n = 1; n <= 8; n++) {
        r.fire();
        r.run(r.m.released(7));
        expect(
          r.run(r.m.held(7, at: _s * 20)),
          [ReportFailure(NetworkCause.network, n)],
        );
        delays.add(r.delay);
      }
      expect(delays, [
        _s * 2,
        _s * 4,
        _s * 8,
        _s * 16,
        _s * 30,
        _s * 30,
        _s * 30,
        _s * 30,
      ]);
    });

    test('gives up after giveUpAfter, then play() tries with a new budget', () {
      final r = _Rig()..m.giveUpAfter = const Duration(seconds: 10);
      r.run(r.m.held(7, at: _s * 20));
      // The budget runs out at a timer (no attempt) or at a failure.
      for (var n = 0; n < 10 && r.timer != null; n++) {
        if (r.fire().contains(GiveUp.effect)) break;
        r.run(r.m.released(7));
        r.run(r.m.held(7, at: _s * 20));
      }
      expect(r.all.whereType<GiveUp>(), hasLength(1));
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      expect(r.timer, isNull);
      expect(
        r.all.whereType<ReportFailure>().where((f) => f.givenUp),
        hasLength(1),
      );
      // Held again while given up: nothing.
      expect(r.run(r.m.held(7, at: _s * 20)), isEmpty);
      expect(r.run(r.m.play()), [TryHeld.effect]);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
    });

    test('a pause stops the attempts, play() tries at once', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.run(r.m.pause());
      expect(r.timer, isNull);
      expect(r.m.wait.nextRetryAt, isNull);
      r.clock = r.clock.add(const Duration(hours: 1));
      expect(r.run(r.m.play()), [TryHeld.effect], reason: 'a new budget');
    });

    test('the user seeks: the seek is the attempt, the playback has to pass '
        'its target', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      expect(r.run(r.m.seek(_s * 5)), isEmpty);
      expect(r.timer, isNull);
      expect(r.m.wait.attempt, 1);
      r.run(r.m.released(7));
      expect(r.run(r.m.progress(7, _s * 6)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
    });

    test('retry() tries at once, also paused', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.run(r.m.pause());
      expect(r.run(r.m.retry()), [TryHeld.effect]);
    });
  });

  group('a read error while the cache plays', () {
    test('tries the read again in silence, and ends past the cache end', () {
      final r = _Rig();
      expect(r.run(r.m.readError(3, resumeAt: _s * 40)), isEmpty);
      expect(r.m.wait.phase, NetworkWaitPhase.reading);
      expect(r.fire(), [TryRead.effect]);
      expect(r.delay, _s * 2, reason: 'the answer is due by the next delay');
      r.run(r.m.readResumed(3));
      expect(r.timer, isNull);
      expect(r.run(r.m.progress(3, _s * 41)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
    });

    test('no answer by the next delay is a failure', () {
      final r = _Rig();
      r.run(r.m.readError(3, resumeAt: _s * 40));
      r.fire();
      expect(r.fire(), [const ReportFailure(NetworkCause.network, 1)]);
      expect(r.delay, _s * 2);
      expect(r.fire(), [TryRead.effect]);
    });

    test('the cache runs dry: the hold takes over', () {
      final r = _Rig();
      r.run(r.m.readError(3, resumeAt: _s * 40));
      r.fire();
      expect(
        r.run(r.m.held(3, at: _s * 40)),
        [const ReportFailure(NetworkCause.network, 1)],
      );
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.fire(), [TryHeld.effect]);
    });
  });

  group('an entry that failed to open', () {
    test('opens it again; FILE_LOADED and playback end the episode', () {
      final r = _Rig();
      expect(r.run(r.m.openFailed(9, NetworkCause.server)), isEmpty);
      expect(r.m.wait.cause, NetworkCause.server);
      expect(r.fire(), [const TryOpen(9)]);
      expect(r.timer, isNull, reason: 'an open answers, after its timeout');
      expect(
        r.run(r.m.openFailed(9, NetworkCause.server)),
        [const ReportFailure(NetworkCause.server, 1)],
      );
      expect(r.fire(), [const TryOpen(9)]);
      r.run(r.m.opened(9));
      r.run(r.m.progress(9, const Duration(milliseconds: 100)));
      expect(r.m.wait, NetworkWait.none);
    });

    test('a seek does nothing to it', () {
      final r = _Rig();
      r.run(r.m.openFailed(9, NetworkCause.blocked));
      expect(r.run(r.m.seek(_s * 5)), isEmpty);
      expect(r.delay, _s);
    });
  });

  group('moving away', () {
    test('reset() ends the episode and its timer', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.run(r.m.reset());
      expect(r.timer, isNull);
      expect(r.m.wait, NetworkWait.none);
      expect(r.run(r.m.timer(1)), isEmpty);
    });

    test('an error of another entry starts its own episode', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.fire();
      expect(r.run(r.m.openFailed(8, NetworkCause.network)), isEmpty);
      expect(r.m.entryId, 8);
      expect(r.m.wait.attempt, 0);
      expect(r.delay, _s);
    });

    test('the playback of another entry does not end it', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.run(r.m.progress(8, _s * 30));
      expect(r.m.entryId, 7);
    });

    test('a stale timer does nothing', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      final old = r.timer!.token;
      r.run(r.m.pause());
      r.run(r.m.play());
      expect(r.run(r.m.timer(old)), isEmpty);
    });
  });

  test('never gives up with giveUpAfter null', () {
    final r = _Rig()..m.giveUpAfter = null;
    r.run(r.m.held(7, at: _s * 20));
    for (var n = 0; n < 40; n++) {
      r.fire();
      r.run(r.m.released(7));
      r.run(r.m.held(7, at: _s * 20));
    }
    expect(r.m.wait.phase, NetworkWaitPhase.waiting);
    expect(r.all.whereType<GiveUp>(), isEmpty);
  });
}
