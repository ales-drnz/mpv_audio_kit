// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// RecoveryMachine, the recovery of an entry from a network error, driven
// by hand with a clock the test moves: the delays, the silent first
// error, the failures, the give-up, pause and play, the user's seek, the
// way out through the playback.

import 'package:mpv_audio_kit/src/internals/transport/recovery_effects.dart';
import 'package:mpv_audio_kit/src/internals/transport/recovery_machine.dart';
import 'package:mpv_audio_kit/src/types/state/network_wait.dart';
import 'package:test/test.dart';

/// A machine with a clock the test moves, and the timer it asked for.
final class _Rig {
  _Rig({bool resolver = false}) {
    m = RecoveryMachine(now: () => clock)..hasResolver = resolver;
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

  /// The segments after the one left out at [at] are refused too, [more] of
  /// them left out in turn: returns what the next refusal brings.
  List<RecoveryEffect> runsOut(
    Duration at, {
    int more = RecoveryMachine.holes - 1,
  }) {
    for (var n = 0; n < more; n++) {
      run(m.released(7));
      expect(run(m.gone(7, at: at, canSkip: true)), [SkipSegment.effect]);
    }
    run(m.released(7));
    return run(m.gone(7, at: at, canSkip: true));
  }

  /// The last source of an entry, which stops at [at] as the one before it did,
  /// has nothing there either: returns what comes once it left out all it may.
  List<RecoveryEffect> lastSource(Duration at) {
    expect(run(m.gone(7, at: at, canSkip: true)), [SkipSegment.effect]);
    return runsOut(at, more: RecoveryMachine.gap - 1);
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
      expect(r.delay, _s * 2, reason: 'the deadline of the answer');
      expect(r.run(r.m.released(7)), isEmpty);
      expect(r.m.wait.nextRetryAt, isNull, reason: 'answered');
      expect(r.run(r.m.progress(7, _s * 19)), isEmpty);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.run(r.m.progress(7, _s * 21)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
    });

    test('a hold at the end of a track that loops ends when the playback '
        'starts over, never past the point', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 100));
      r.fire();
      r.run(r.m.released(7));
      expect(r.run(r.m.progress(7, _s * 99 + _s ~/ 2)), isEmpty);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      // Loop.file or an A-B loop: the playback went through what the hold
      // stopped, and starts over.
      expect(r.run(r.m.progress(7, _s ~/ 10)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
    });

    test('a hold on the seek of a loop back to the start waits for the '
        'start: the position that says so comes after the hold', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 100));
      r.run(r.m.progress(7, Duration.zero));
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.fire(), [TryHeld.effect]);
      r.run(r.m.released(7));
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.run(r.m.progress(7, _s ~/ 20)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
    });

    test('a position told late, before a seek of the user back, moves no '
        'point', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.run(r.m.seek(_s * 60));
      r.run(r.m.progress(7, _s * 20));
      r.run(r.m.released(7));
      r.run(r.m.progress(7, _s * 21));
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.m.resumeAt, _s * 60);
    });

    test('a seek of the user back from near the point does not end the '
        'wait', () {
      final r = _Rig();
      r.run(r.m.readError(7, resumeAt: _s * 100));
      r.run(r.m.progress(7, _s * 99 + _s ~/ 2));
      r.run(r.m.seek(_s * 10));
      r.run(r.m.progress(7, _s * 10));
      expect(r.m.wait.phase, NetworkWaitPhase.reading);
    });

    test(
      'the seek of an attempt, back to the point, does not end the wait',
      () {
        final r = _Rig();
        r.run(r.m.held(7, at: _s * 20));
        r.fire();
        r.run(r.m.released(7));
        // The output had played on past the point, then the seek went back.
        r.run(r.m.progress(7, _s * 20 - _s ~/ 2));
        expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      },
    );

    test('an answer whose read never goes on (no timeout of the protocol) '
        'still gives up at the budget, with no new attempt', () {
      final r = _Rig()..m.giveUpAfter = const Duration(seconds: 30);
      r.run(r.m.held(7, at: _s * 20));
      expect(r.fire(), [TryHeld.effect]);
      r.run(r.m.released(7));
      final effects = <RecoveryEffect>[];
      for (var n = 0; n < 20 && r.timer != null; n++) {
        effects.addAll(r.fire());
      }
      expect(effects, [
        const ReportFailure(NetworkCause.network, 1, givenUp: true),
        GiveUp.effect,
      ]);
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      expect(
        r.clock.difference(_Rig().clock),
        lessThanOrEqualTo(const Duration(seconds: 35)),
      );
    });

    test('a failed attempt reports it and waits longer each time', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      final delays = <Duration?>[];
      for (var n = 1; n <= 8; n++) {
        r.fire();
        r.run(r.m.released(7));
        expect(r.run(r.m.held(7, at: _s * 20)), [
          ReportFailure(NetworkCause.network, n),
        ]);
        delays.add(r.delay);
      }
      expect(delays, [
        _s * 2,
        _s * 4,
        _s * 5,
        _s * 5,
        _s * 5,
        _s * 5,
        _s * 5,
        _s * 5,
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
      expect(r.delay, _s * 2, reason: 'the deadline of the answer');
      expect(r.m.wait.attempt, 1);
      r.run(r.m.released(7));
      expect(r.run(r.m.progress(7, _s * 6)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
    });

    test('an attempt the core does not answer failed by its deadline: the '
        'hold a seek ends and the same read starts again can be one '
        'notification, or none', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      expect(r.fire(), [TryHeld.effect]);
      // The deadline is the next delay: the next attempt goes out with the
      // failure, not one delay later.
      expect(r.fire(), [
        const ReportFailure(NetworkCause.network, 1),
        TryHeld.effect,
      ]);
      expect(r.delay, _s * 4);
    });

    test('attempts the core never answers come 1, 2, 4 and then 5 s apart, '
        'as the docs say', () {
      final r = _Rig();
      final start = r.clock;
      r.run(r.m.held(7, at: _s * 20));
      final at = <int>[];
      while (at.length < 8) {
        if (r.fire().contains(TryHeld.effect)) {
          at.add(r.clock.difference(start).inSeconds);
        }
      }
      expect(at, [1, 3, 7, 12, 17, 22, 27, 32]);
    });

    test('the read error the core reports with the hold, or after it, '
        'leaves it held: the read again from the end of the cache would not '
        'wake a decoder that reached its end', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.run(r.m.readError(7, resumeAt: _s * 20));
      expect(r.m.mode, RecoveryMode.held);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.fire(), [TryHeld.effect]);
    });

    test('only the end of the hold answers a seek: the read error a seek '
        'clears is no answer while the core still holds', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.fire();
      expect(r.run(r.m.readResumed(7)), isEmpty);
      expect(r.delay, _s * 2, reason: 'the deadline stays');
      expect(r.fire(), [
        const ReportFailure(NetworkCause.network, 1),
        TryHeld.effect,
      ]);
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
      expect(r.m.wait.nextRetryAt, isNull);
      expect(r.fire(), isEmpty, reason: 'answered: the budget only');
      expect(r.run(r.m.progress(3, _s * 41)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
    });

    test('no answer by the next delay is a failure, and the next attempt', () {
      final r = _Rig();
      r.run(r.m.readError(3, resumeAt: _s * 40));
      r.fire();
      expect(r.fire(), [
        const ReportFailure(NetworkCause.network, 1),
        TryRead.effect,
      ]);
      expect(r.delay, _s * 4);
    });

    test('the cache runs dry: the hold takes over', () {
      final r = _Rig();
      r.run(r.m.readError(3, resumeAt: _s * 40));
      r.fire();
      expect(r.run(r.m.held(3, at: _s * 40)), [
        const ReportFailure(NetworkCause.network, 1),
      ]);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.fire(), [TryHeld.effect]);
    });

    test('while the cache plays there is no give-up: the budget starts '
        'where the playback stops', () {
      final r = _Rig()..m.giveUpAfter = _s * 10;
      r.run(r.m.readError(3, resumeAt: _s * 400));
      for (var n = 0; n < 10; n++) {
        expect(r.fire(), isNot(contains(GiveUp.effect)));
      }
      expect(r.m.wait.phase, NetworkWaitPhase.reading);
      expect(
        r.run(r.m.held(3, at: _s * 400)),
        isNot(contains(GiveUp.effect)),
        reason: 'the wait starts now',
      );
      final from = r.clock;
      for (var n = 0; n < 20 && !r.all.contains(GiveUp.effect); n++) {
        r.fire();
      }
      expect(r.clock.difference(from), greaterThanOrEqualTo(_s * 10));
    });

    test('an answered read that caches on ends the wait, far from the end '
        'of the cache it had', () {
      final r = _Rig()..m.giveUpAfter = _s * 10;
      r.run(r.m.readError(3, resumeAt: _s * 400));
      // A cache end told late, of what was read before the error.
      expect(r.run(r.m.cached(3, _s * 401)), isEmpty);
      r.fire();
      r.run(r.m.readResumed(3));
      r.run(r.m.cached(3, _s * 401));
      expect(r.m.wait.phase, NetworkWaitPhase.reading, reason: 'no new data');
      r.run(r.m.cached(3, _s * 402));
      expect(r.m.wait, NetworkWait.none);
      expect(r.timer, isNull);
    });

    test('a cache that grew before the core answered ends the wait at the '
        'answer', () {
      final r = _Rig();
      r.run(r.m.readError(3, resumeAt: _s * 400));
      r.fire();
      // A server fast enough: the rest came at once, told ahead of the
      // answer and never again.
      expect(r.run(r.m.cached(3, _s * 900)), isEmpty);
      r.run(r.m.readResumed(3));
      expect(r.m.wait, NetworkWait.none);
    });

    test('a cache that grew for an attempt that failed is no answer to the '
        'next one', () {
      final r = _Rig();
      r.run(r.m.readError(3, resumeAt: _s * 400));
      r.fire();
      r.run(r.m.cached(3, _s * 410));
      expect(r.fire(), contains(TryRead.effect), reason: 'no answer in time');
      r.run(r.m.readResumed(3));
      expect(r.m.wait.phase, NetworkWaitPhase.reading);
    });

    test('an answered read that never caches on does not pause what the '
        'cache plays, and gives up once the playback stops', () {
      final r = _Rig()..m.giveUpAfter = _s * 10;
      r.run(r.m.readError(3, resumeAt: _s * 400));
      r.fire();
      r.run(r.m.readResumed(3));
      for (var n = 0; n < 20; n++) {
        r.run(r.m.progress(3, _s * (10 + 2 * n)));
        expect(r.fire(), isEmpty);
      }
      // A read that hangs, with no timeout of its protocol: the cache ran
      // dry, with no error and no hold to tell it.
      final from = r.clock;
      for (var n = 0; n < 20 && r.timer != null; n++) {
        r.fire();
      }
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      expect(r.clock.difference(from), lessThanOrEqualTo(_s * 15));
    });

    test('a Retry-After told while the cache plays does not outlast the '
        'budget once the entry is held', () {
      final r = _Rig()..m.giveUpAfter = _s * 30;
      r.run(
        r.m.readError(
          3,
          resumeAt: _s * 40,
          cause: NetworkCause.server,
          retryAfter: _s * 3600,
        ),
      );
      expect(r.delay, _s * 3600, reason: 'the cache plays: no budget');
      r.clock = r.clock.add(_s * 20);
      r.run(
        r.m.held(
          3,
          at: _s * 40,
          cause: NetworkCause.server,
          retryAfter: _s * 3600,
        ),
      );
      expect(r.delay, _s * 30);
      expect(r.fire(), contains(GiveUp.effect));
    });

    test('a Retry-After told while the cache plays is not waited anew by '
        'the hold', () {
      final r = _Rig()..m.giveUpAfter = _s * 60;
      void told(List<RecoveryEffect> e) => r.run(e);
      told(
        r.m.readError(
          3,
          resumeAt: _s * 40,
          cause: NetworkCause.server,
          retryAfter: _s * 30,
        ),
      );
      r.clock = r.clock.add(_s * 20);
      told(
        r.m.held(
          3,
          at: _s * 40,
          cause: NetworkCause.server,
          retryAfter: _s * 30,
        ),
      );
      expect(
        r.m.wait.nextRetryAt!.difference(r.clock),
        _s * 10,
        reason: 'the 30 s told 20 s ago',
      );
    });
  });

  group('an entry that failed to open', () {
    test('the position the core drops while the entry opens again is no '
        'loop: the wait and its point stay', () {
      final r = _Rig();
      r.run(r.m.progress(7, _s * 42));
      r.run(r.m.held(7, at: _s * 42, cause: NetworkCause.blocked));
      r.run(r.m.progress(7, _s * 42));
      expect(r.fire(), [TryOpen(7, at: _s * 42)]);
      expect(r.run(r.m.progress(7, Duration.zero)), isEmpty);
      expect(r.m.entryId, 7);
      r.run(r.m.openFailed(7, NetworkCause.blocked));
      r.run(r.m.progress(7, Duration.zero));
      expect(r.fire(), [TryOpen(7, at: _s * 42)]);
    });

    test('opens it again; FILE_LOADED and playback end the episode', () {
      final r = _Rig();
      expect(r.run(r.m.openFailed(9, NetworkCause.server)), isEmpty);
      expect(r.m.wait.cause, NetworkCause.server);
      expect(r.fire(), [const TryOpen(9)]);
      expect(r.timer, isNull, reason: 'an open answers, after its timeout');
      expect(r.run(r.m.openFailed(9, NetworkCause.server)), [
        const ReportFailure(NetworkCause.server, 1),
      ]);
      expect(r.fire(), [const TryOpen(9)]);
      r.run(r.m.opened(9));
      r.run(r.m.progress(9, const Duration(milliseconds: 100)));
      expect(r.m.wait, NetworkWait.none);
    });

    test('a seek opens it at once from there, and one while that open '
        'is in flight moves the point only', () {
      final r = _Rig();
      r.run(r.m.openFailed(9, NetworkCause.blocked));
      expect(r.run(r.m.seek(_s * 5)), [TryOpen(9, at: _s * 5)]);
      expect(r.run(r.m.seek(_s * 8)), isEmpty);
      expect(r.m.wait.attempt, 1);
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

  group('a held entry that cannot seek', () {
    test('opens again from its start when that loses nothing', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      expect(r.fire(), [TryHeld.effect]);
      expect(r.run(r.m.unseekable(canReopen: true)), [const TryOpen(7)]);
      expect(r.m.mode, RecoveryMode.open);
      expect(
        r.timer,
        isNull,
        reason:
            'the open ends with END_FILE: no deadline of the held '
            'attempt left to start it again',
      );
      // The open fails: an attempt that failed, on the open from now on.
      expect(r.run(r.m.openFailed(7, NetworkCause.network)), [
        const ReportFailure(NetworkCause.network, 1),
      ]);
      expect(r.fire(), [const TryOpen(7)]);
      // It opens and plays from its start: the wait is over.
      r.run(r.m.opened(7));
      r.run(r.m.progress(7, const Duration(milliseconds: 100)));
      expect(r.m.wait, NetworkWait.none);
    });

    test('gives up otherwise', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.fire();
      expect(r.run(r.m.unseekable(canReopen: false)), [
        const ReportFailure(NetworkCause.network, 1, givenUp: true),
        GiveUp.effect,
      ]);
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
    });

    test('is not about an entry that does not wait held', () {
      final r = _Rig();
      r.run(r.m.openFailed(7, NetworkCause.network));
      expect(r.m.unseekable(canReopen: true), isEmpty);
    });
  });

  group('the attempts of an open', () {
    test('wait 1, 2, 4 and then 5 s each, counted in the state', () {
      final r = _Rig()..m.giveUpAfter = null;
      r.run(r.m.openFailed(9, NetworkCause.network));
      final delays = <Duration?>[r.delay];
      for (var n = 1; n <= 7; n++) {
        expect(r.fire(), [const TryOpen(9)]);
        expect(r.m.wait.attempt, n);
        expect(r.m.wait.nextRetryAt, isNull, reason: 'the open is in course');
        expect(r.run(r.m.openFailed(9, NetworkCause.network)), [
          ReportFailure(NetworkCause.network, n),
        ]);
        expect(r.m.wait.nextRetryAt, r.clock.add(r.delay!));
        delays.add(r.delay);
      }
      expect(delays, [
        _s,
        _s * 2,
        _s * 4,
        _s * 5,
        _s * 5,
        _s * 5,
        _s * 5,
        _s * 5,
      ]);
    });

    test('give up at the failure that ends the budget', () {
      final r = _Rig()..m.giveUpAfter = _s * 10;
      r.run(r.m.openFailed(9, NetworkCause.server));
      expect(r.fire(), [const TryOpen(9)]);
      // The open took the whole budget, as one that waits on the network
      // timeout does.
      r.clock = r.clock.add(_s * 10);
      expect(r.run(r.m.openFailed(9, NetworkCause.server)), [
        const ReportFailure(NetworkCause.server, 1),
        const ReportFailure(NetworkCause.server, 1, givenUp: true),
        GiveUp.effect,
      ]);
      expect(r.timer, isNull);
      expect(
        r.m.wait,
        const NetworkWait(
          phase: NetworkWaitPhase.givenUp,
          attempt: 1,
          cause: NetworkCause.server,
        ),
      );
      // Failing again while given up reports nothing more.
      expect(r.run(r.m.openFailed(9, NetworkCause.server)), isEmpty);
    });

    test('the cause of the last failure is the one told', () {
      final r = _Rig();
      r.run(r.m.openFailed(9, NetworkCause.network));
      r.fire();
      expect(r.run(r.m.openFailed(9, NetworkCause.blocked)), [
        const ReportFailure(NetworkCause.blocked, 1),
      ]);
      expect(r.m.wait.cause, NetworkCause.blocked);
      r.fire();
      expect(r.run(r.m.openFailed(9, NetworkCause.server)), [
        const ReportFailure(NetworkCause.server, 2),
      ]);
      expect(r.m.wait.cause, NetworkCause.server);
    });

    test('a new budget changes the next attempt, not the one in course', () {
      final r = _Rig()..m.giveUpAfter = const Duration(minutes: 5);
      r.run(r.m.openFailed(9, NetworkCause.network));
      expect(r.fire(), [const TryOpen(9)]);
      expect(r.run(r.m.openFailed(9, NetworkCause.network)), [
        const ReportFailure(NetworkCause.network, 1),
      ]);
      r.m.giveUpAfter = _s;
      // The timer fires on time past the new budget: no attempt.
      expect(r.fire(), [
        const ReportFailure(NetworkCause.network, 1, givenUp: true),
        GiveUp.effect,
      ]);
    });

    test('a timer that fires late past the budget (the app slept) still '
        'tries once', () {
      final r = _Rig()..m.giveUpAfter = _s * 10;
      r.run(r.m.openFailed(9, NetworkCause.network));
      // The app slept 6 minutes: the timer of 1 s fires then.
      r.clock = r.clock.add(const Duration(minutes: 6));
      expect(r.fire(), [const TryOpen(9)]);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      // It fails: the give-up does not follow at once.
      expect(r.run(r.m.openFailed(9, NetworkCause.network)), [
        const ReportFailure(NetworkCause.network, 1),
      ]);
      expect(r.delay, _s * 2);
    });

    test('an attempt whose deadline fires late (the app slept) is tried '
        'again once, not given up', () {
      final r = _Rig()..m.giveUpAfter = _s * 10;
      r.run(r.m.held(7, at: _s * 20));
      expect(r.fire(), [TryHeld.effect]);
      r.clock = r.clock.add(const Duration(minutes: 6));
      expect(r.fire(), [TryHeld.effect]);
    });

    test('a read the core took again whose deadline fires late (the app '
        'slept) is tried again once, not given up', () {
      final r = _Rig()..m.giveUpAfter = _s * 10;
      r.run(r.m.held(7, at: _s * 20));
      expect(r.fire(), [TryHeld.effect]);
      r.run(r.m.released(7));
      r.clock = r.clock.add(const Duration(minutes: 6));
      expect(r.fire(), [TryHeld.effect]);
    });

    test('an answer of another entry, or a second one, does nothing', () {
      final r = _Rig();
      r.run(r.m.openFailed(9, NetworkCause.network));
      r.fire();
      expect(r.run(r.m.opened(8)), isEmpty);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      r.run(r.m.opened(9));
      expect(r.m.opened(9), isEmpty);
      expect(
        r.m.wait.phase,
        NetworkWaitPhase.waiting,
        reason: 'not played yet',
      );
      expect(r.m.wait.nextRetryAt, isNull);
      expect(r.fire(), isEmpty, reason: 'answered: the budget only');
    });
  });

  group('a source that is gone', () {
    const at20 = Duration(seconds: 20);
    const blocked = NetworkCause.blocked;

    // Held at 20 s, the entry opened again and stops there once more. Without
    // a resolver the source lacked more than it may in a row before that.
    _Rig refusedAgain({Duration? plays, bool resolver = true}) {
      final r = _Rig(resolver: resolver);
      if (!resolver) {
        expect(r.run(r.m.gone(7, at: at20)), [SkipSegment.effect]);
      }
      expect(resolver ? r.run(r.m.gone(7, at: at20)) : r.runsOut(at20), [
        const TryOpen(7, at: at20),
      ]);
      r.run(r.m.opened(7));
      if (plays != null) r.run(r.m.progress(7, plays));
      expect(r.run(r.m.gone(7, at: plays ?? Duration.zero)), [
        SkipSegment.effect,
      ]);
      return r;
    }

    test('opens again at once where it stopped, silently', () {
      final r = _Rig(resolver: true);
      expect(r.run(r.m.gone(7, at: at20)), [const TryOpen(7, at: at20)]);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.m.wait.cause, blocked);
      expect(r.m.wait.attempt, 1);
      expect(r.m.renews(7), isTrue);
      expect(r.m.renews(8), isFalse);
      r.run(r.m.opened(7));
      expect(r.run(r.m.progress(7, _s * 21)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
      expect(r.m.renews(7), isFalse);
    });

    test('nothing is tried while the cache plays, whatever is called', () {
      final r = _Rig(resolver: true);
      expect(r.run(r.m.readGone(7, resumeAt: _s * 30)), isEmpty);
      expect(r.m.wait.phase, NetworkWaitPhase.reading);
      expect(r.timer, isNull);
      expect(r.run(r.m.play()), isEmpty);
      expect(r.run(r.m.retry()), isEmpty);
      expect(r.timer, isNull);
      r.run(r.m.starved(7, true));
      expect(r.run(r.m.gone(7, at: _s * 30)), [
        const TryOpen(7, at: Duration(seconds: 30)),
      ]);
    });

    test('found by a read tried again while the cache plays, that attempt '
        'failed and the next is the open', () {
      final r = _Rig(resolver: true);
      r.run(r.m.readError(7, resumeAt: _s * 30));
      expect(r.fire(), [TryRead.effect]);
      expect(r.run(r.m.readGone(7, resumeAt: _s * 30)), [
        const ReportFailure(blocked, 1),
      ]);
      expect(r.timer, isNull);
      expect(r.run(r.m.gone(7, at: _s * 30)), [
        const TryOpen(7, at: Duration(seconds: 30)),
      ]);
    });

    test('found by a held entry that waited for the server, it opens again '
        'at once', () {
      for (final cause in [NetworkCause.network, NetworkCause.server]) {
        final r = _Rig(resolver: true);
        r.run(r.m.held(7, at: at20, cause: cause));
        for (var n = 0; n < 4; n++) {
          expect(r.fire(), contains(TryHeld.effect));
        }
        r.run(r.m.released(7));
        expect(r.run(r.m.gone(7, at: at20)), [
          const ReportFailure(blocked, 4),
          const TryOpen(7, at: at20),
        ]);
        // Not those of the outage: this source is the first that fails.
        r.run(r.m.opened(7));
        expect(r.run(r.m.gone(7, at: at20)), [SkipSegment.effect]);
        expect(r.runsOut(at20), [const ReportFailure(blocked, 5)]);
      }
    });

    test('the read error told with the hold, or after it, changes '
        'nothing', () {
      final r = _Rig(resolver: true);
      r.run(r.m.gone(7, at: at20));
      expect(r.run(r.m.readGone(7, resumeAt: at20)), isEmpty);
      expect(r.m.mode, RecoveryMode.open);
      r.run(r.m.opened(7));
      expect(r.run(r.m.readGone(7, resumeAt: Duration.zero)), isEmpty);
      expect(r.run(r.m.gone(7, at: at20)), [SkipSegment.effect]);
      expect(r.run(r.m.readGone(7, resumeAt: at20)), isEmpty);
      r.run(r.m.released(7));
      expect(r.run(r.m.progress(7, _s * 26)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
    });

    test('a fresh source that stops there too leaves out one segment, and '
        'the playback past it gives the attempts back', () {
      final r = refusedAgain();
      expect(r.all.whereType<ReportFailure>(), isEmpty);
      r.run(r.m.released(7));
      r.run(r.m.progress(7, _s * 26));
      expect(r.m.wait, NetworkWait.none);
      // Gone further on: a fresh source first, as the first time.
      expect(r.run(r.m.gone(7, at: _s * 40)), [
        const TryOpen(7, at: Duration(seconds: 40)),
      ]);
      expect(r.m.wait.attempt, 1);
    });

    test('a few samples played past the point are the same place', () {
      refusedAgain(plays: at20 + _s ~/ 5);
    });

    test('the same place is where the cache ends, however far behind it the '
        'output was', () {
      final r = _Rig(resolver: true);
      r.run(r.m.gone(7, at: _s * 17, cachedTo: _s * 18));
      r.run(r.m.opened(7));
      // At three times the speed the output has more to play out.
      r.run(r.m.progress(7, _s * 17 + _s ~/ 5));
      expect(r.m.wait, NetworkWait.none);
      expect(r.run(r.m.gone(7, at: _s * 18, cachedTo: _s * 18)), [
        SkipSegment.effect,
      ]);
    });

    test('a fresh source that stops well before the point failed', () {
      final r = _Rig(resolver: true);
      r.run(r.m.gone(7, at: at20));
      r.run(r.m.opened(7));
      r.m.startsOver(7);
      r.run(r.m.progress(7, _s * 5));
      expect(r.run(r.m.gone(7, at: _s * 5)), [const ReportFailure(blocked, 1)]);
    });

    test('a source that lacks more than five in a row failed, and the ones '
        'after it get past one there, but for the last one; after three the '
        'entry fails', () {
      final r = refusedAgain();
      for (var n = 1; n < 3; n++) {
        final last = n == 1
            ? r.runsOut(at20)
            : (r..run(r.m.released(7))).run(
                r.m.gone(7, at: at20, canSkip: true),
              );
        expect(last, [ReportFailure(blocked, n)]);
        expect(r.delay, _s * (2 * n));
        expect(r.fire(), [const TryOpen(7, at: at20)]);
        r.run(r.m.opened(7));
        if (n == 1) {
          expect(r.run(r.m.gone(7, at: at20, canSkip: true)), [
            SkipSegment.effect,
          ]);
        }
      }
      expect(r.lastSource(at20), [
        const ReportFailure(blocked, 3),
        const SkipEntry(7),
      ]);
      expect(r.m.wait, NetworkWait.none);
      expect(r.timer, isNull);
    });

    test('refused well past the segment left out, what lay between played: '
        'another loss, with its own attempts', () {
      for (final resolver in [true, false]) {
        final r = refusedAgain(resolver: resolver);
        r.run(r.m.released(7));
        for (var n = 0; n < 4; n++) {
          final hole = _s * (24 + 4 * n);
          if (!resolver) {
            expect(r.run(r.m.gone(7, at: hole, canSkip: true)), [
              SkipSegment.effect,
            ]);
          }
          expect(
            resolver
                ? r.run(r.m.gone(7, at: hole, canSkip: true))
                : r.runsOut(hole),
            [TryOpen(7, at: hole)],
          );
          expect(r.m.wait.attempt, 1);
          r.run(r.m.opened(7));
          expect(r.run(r.m.gone(7, at: hole, canSkip: true)), [
            SkipSegment.effect,
          ]);
          r.run(r.m.released(7));
        }
        expect(r.all.whereType<ReportFailure>(), isEmpty);
      }
    });

    test('a fresh source that reads on past the point and stops there asks '
        'for another', () {
      final r = _Rig(resolver: true);
      r.run(r.m.gone(7, at: at20));
      r.run(r.m.opened(7));
      expect(r.run(r.m.gone(7, at: _s * 40)), [
        const TryOpen(7, at: Duration(seconds: 40)),
      ]);
    });

    test('the attempts a busy server had are not its refusals', () {
      final r = _Rig()..m.hasResolver = true;
      const server = NetworkCause.server;
      r.run(r.m.held(7, at: at20, cause: server));
      for (var n = 0; n < 3; n++) {
        r.fire();
        r.run(r.m.held(7, at: at20, cause: server));
      }
      expect(r.run(r.m.gone(7, at: at20, canSkip: true)), [
        const TryOpen(7, at: at20),
      ]);
      r.run(r.m.opened(7));
      expect(r.run(r.m.gone(7, at: at20, canSkip: true)), [SkipSegment.effect]);
      // The first fresh source failed, the next entry does not play yet.
      expect(r.runsOut(at20), [const ReportFailure(blocked, 4)]);
      expect(r.delay, _s * 2);
    });

    test('nor are those of an outage, once it played again and stops at the '
        'same place', () {
      final r = _Rig()..m.hasResolver = true;
      r.run(r.m.held(7, at: at20));
      for (var n = 0; n < 3; n++) {
        r.fire();
        r.run(r.m.held(7, at: at20));
      }
      r.run(r.m.gone(7, at: at20));
      r.run(r.m.opened(7));
      r.run(r.m.progress(7, at20 + _s ~/ 5));
      expect(r.m.wait, NetworkWait.none);
      expect(r.run(r.m.gone(7, at: at20, canSkip: true)), [SkipSegment.effect]);
      expect(r.runsOut(at20).single, isA<ReportFailure>());
      expect(r.m.entryId, 7);
    });

    test('told by the read of a source opened again, the cache plays and '
        'ends the wait', () {
      final r = _Rig(resolver: true);
      r.run(r.m.gone(7, at: at20));
      r.run(r.m.opened(7));
      expect(r.run(r.m.readGone(7, resumeAt: _s * 24)), isEmpty);
      r.run(r.m.progress(7, _s * 21));
      expect(r.m.wait, NetworkWait.none);
    });

    test('without a resolver there is one other source: the same URL opened '
        'again', () {
      final r = refusedAgain(resolver: false);
      expect(r.runsOut(at20, more: RecoveryMachine.gap - 1), [
        const ReportFailure(blocked, 1),
        const SkipEntry(7),
      ]);
    });

    test('with none to play in its place it waits, then gives up', () {
      final r = refusedAgain();
      r.m.giveUpAfter = const Duration(seconds: 30);
      for (var n = 0; n < 20; n++) {
        r.run(r.m.released(7));
        r.run(r.m.gone(7, at: at20));
        r.fire();
        if (r.m.wait.phase == NetworkWaitPhase.givenUp) break;
        r.run(r.m.opened(7));
        r.run(r.m.gone(7, at: at20));
      }
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      expect(r.all, contains(GiveUp.effect));
      expect(r.run(r.m.play()), [const TryOpen(7, at: at20)]);
    });

    test('no answer to the skip by its deadline is a refusal', () {
      final r = refusedAgain();
      expect(r.delay, greaterThan(_s * 3), reason: 'the core asks for 3 s');
      expect(r.fire(), [const ReportFailure(blocked, 1)]);
      expect(r.fire(), [const TryOpen(7, at: at20)]);
    });

    test('a source without segments has failed at the first refusal', () {
      final r = refusedAgain();
      expect(r.run(r.m.unskippable(canSkip: true)), [
        const ReportFailure(blocked, 1),
        const SkipEntry(7),
      ]);
      expect(r.run(r.m.unskippable(canSkip: true)), isEmpty);
      final alone = refusedAgain();
      expect(alone.run(alone.m.unskippable()), [
        const ReportFailure(blocked, 1),
      ]);
      expect(alone.m.wait.phase, NetworkWaitPhase.waiting);
      expect(alone.delay, _s * 2);
    });

    test('paused, no step goes out until play()', () {
      final r = _Rig(resolver: true);
      expect(r.run(r.m.gone(7, at: at20, paused: true)), isEmpty);
      expect(r.timer, isNull);
      expect(r.run(r.m.play()), [const TryOpen(7, at: at20)]);
      // Paused while it opens.
      r.run(r.m.pause());
      expect(r.run(r.m.gone(7, at: at20, paused: true)), isEmpty);
      expect(r.timer, isNull);
      expect(r.run(r.m.play()), [SkipSegment.effect]);
      // Paused while it reads the next segment: the entry stays.
      r.run(r.m.pause());
      expect(r.run(r.m.unskippable(canSkip: true)), [
        const ReportFailure(blocked, 1),
      ]);
      expect(r.timer, isNull);
      expect(r.m.entryId, 7);
    });

    test('a seek of the user to another hole is no failed attempt', () {
      final r = _Rig();
      expect(r.run(r.m.gone(7, at: at20)), [SkipSegment.effect]);
      expect(r.run(r.m.seek(_s * 60)), isEmpty);
      expect(r.run(r.m.released(7)), isEmpty);
      expect(r.run(r.m.gone(7, at: _s * 60)), [SkipSegment.effect]);
    });

    test('a seek of the user is another place: a fresh source again', () {
      final r = refusedAgain();
      r.run(r.m.seek(_s * 60));
      expect(r.run(r.m.unskippable(canSkip: true)), isEmpty);
      expect(
        r.run(r.m.gone(7, at: _s * 60)).last,
        const TryOpen(7, at: Duration(seconds: 60)),
      );
    });

    test('an open that fails on the network still needs a fresh URL; a '
        'network error of the fresh source reads on', () {
      final r = _Rig();
      r.run(r.m.gone(7, at: at20));
      r.run(r.m.openFailed(7, NetworkCause.network));
      expect(r.m.renews(7), isTrue);
      expect(r.fire(), [const TryOpen(7, at: at20)]);
      r.run(r.m.opened(7));
      r.run(r.m.held(7, at: at20));
      expect(r.m.renews(7), isFalse);
      expect(r.fire(), [TryHeld.effect]);
    });
  });

  group('a source that is gone, without a resolver', () {
    const at20 = Duration(seconds: 20);
    const blocked = NetworkCause.blocked;

    test('a segment missing alone is left out, and nothing opens again', () {
      final r = _Rig();
      for (final hole in [at20, _s * 24, _s * 60]) {
        expect(r.run(r.m.gone(7, at: hole, canSkip: true)), [
          SkipSegment.effect,
        ]);
        expect(r.m.wait.phase, NetworkWaitPhase.waiting);
        expect(r.m.wait.cause, blocked);
        r.run(r.m.released(7));
        r.run(r.m.progress(7, hole + _s * 2));
        expect(r.m.wait, NetworkWait.none);
        expect(r.m.takeRetakes(), 0);
      }
      expect(r.all.whereType<TryOpen>(), isEmpty);
      expect(r.all.whereType<ReportFailure>(), isEmpty);
    });

    test('while the cache plays it is left out at once, and the wait is '
        'over when the core reads on', () {
      final r = _Rig();
      expect(r.run(r.m.readGone(7, resumeAt: _s * 30)), [SkipSegment.effect]);
      expect(r.m.wait.phase, NetworkWaitPhase.reading);
      expect(r.run(r.m.play()), isEmpty);
      expect(r.run(r.m.retry()), isEmpty);
      r.run(r.m.readResumed(7));
      expect(r.m.wait, NetworkWait.none);
      expect(r.timer, isNull);
      // The next loss, further on, is another one.
      r.run(r.m.progress(7, _s * 31));
      expect(r.run(r.m.readGone(7, resumeAt: _s * 33)), [SkipSegment.effect]);
    });

    test('up to five missing in a row are left out where they are, and '
        'nothing opens again', () {
      for (var holes = 2; holes <= RecoveryMachine.holes; holes++) {
        for (final cache in [true, false]) {
          final r = _Rig();
          for (var n = 0; n < holes; n++) {
            expect(
              r.run(
                cache
                    ? r.m.readGone(7, resumeAt: at20)
                    : r.m.gone(7, at: at20, canSkip: true),
              ),
              [SkipSegment.effect],
            );
            r.run(cache ? r.m.readResumed(7) : r.m.released(7));
          }
          r.run(r.m.progress(7, _s * 51));
          expect(r.m.wait, NetworkWait.none);
          expect(r.all.whereType<TryOpen>(), isEmpty);
          expect(r.all.whereType<ReportFailure>(), isEmpty);
          // Further on the count starts over.
          expect(r.run(r.m.gone(7, at: _s * 60)), [SkipSegment.effect]);
          expect(r.runsOut(_s * 60), [
            const TryOpen(7, at: Duration(seconds: 60)),
          ]);
        }
      }
    });

    test('one more, and the source opens again at the first, as none of them '
        'was played', () {
      final r = _Rig();
      r.run(r.m.gone(7, at: at20));
      expect(r.runsOut(at20), [const TryOpen(7, at: at20)]);
      expect(r.m.wait.attempt, 1);
      expect(r.m.takeRetakes(), RecoveryMachine.holes);
      expect(r.m.takeRetakes(), 0, reason: 'once');
      expect(r.all.whereType<ReportFailure>(), isEmpty);
      r.run(r.m.opened(7));
      r.run(r.m.progress(7, _s * 21));
      expect(r.m.wait, NetworkWait.none);
    });

    test('one refused where the playback got to in one report past the one '
        'left out is another loss', () {
      // The playback may be told later than the cache, which got there too.
      for (final told in [22000, 20300]) {
        final r = _Rig();
        r.run(r.m.gone(7, at: at20));
        r.run(r.m.released(7));
        final at = Duration(milliseconds: told);
        r.run(r.m.progress(7, at));
        expect(r.run(r.m.gone(7, at: at, cachedTo: _s * 22)), [
          SkipSegment.effect,
        ]);
        expect(r.runsOut(at), [TryOpen(7, at: at)], reason: '$told');
        expect(r.m.takeRetakes(), RecoveryMachine.holes);
      }
    });

    test('one refused after others that came is another loss', () {
      for (final cache in [true, false]) {
        final r = _Rig();
        r.run(
          cache
              ? r.m.readGone(7, resumeAt: _s * 30)
              : r.m.gone(7, at: _s * 30, cachedTo: _s * 30),
        );
        for (var n = 1; n <= RecoveryMachine.holes + 1; n++) {
          expect(
            r.run(r.m.skipRefused(at: _s * 30, cachedTo: _s * (30 + 6 * n))),
            [SkipSegment.effect],
            reason: 'hole $n',
          );
        }
        expect(r.all.whereType<TryOpen>(), isEmpty);
      }
    });

    test('refused while the cache plays, it opens once that played out', () {
      for (final told in [true, false]) {
        final r = _Rig();
        r.run(r.m.readGone(7, resumeAt: _s * 30));
        for (var n = 1; n <= RecoveryMachine.holes; n++) {
          final skips = n < RecoveryMachine.holes
              ? [SkipSegment.effect]
              : <RecoveryEffect>[];
          if (told) {
            r.run(r.m.readResumed(7));
            r.run(r.m.progress(7, _s * 25));
            expect(r.run(r.m.readGone(7, resumeAt: _s * 30)), skips);
          } else {
            expect(r.run(r.m.skipRefused(canSkip: true)), skips);
          }
        }
        expect(r.m.wait.phase, NetworkWaitPhase.reading);
        expect(r.timer, isNull);
        expect(r.run(r.m.gone(7, at: _s * 30, cachedTo: _s * 30)), [
          const TryOpen(7, at: Duration(seconds: 30)),
        ]);
        expect(r.m.takeRetakes(), RecoveryMachine.holes);
      }
    });

    group('with nothing after the segments left out', () {
      // Held at 20 s, [missing] - 1 segments were left out there, and the core
      // refuses to leave out the one after them, the last of the track.
      (_Rig, List<RecoveryEffect>) rest(int missing, {bool resolver = false}) {
        final r = _Rig(resolver: resolver);
        if (resolver) {
          r.run(r.m.gone(7, at: at20));
          r.run(r.m.opened(7));
        }
        for (var n = 1; n < missing; n++) {
          expect(r.run(r.m.gone(7, at: at20, canSkip: true)), [
            SkipSegment.effect,
          ]);
          r.run(r.m.released(7));
        }
        expect(r.run(r.m.gone(7, at: at20, canSkip: true)), [
          SkipSegment.effect,
        ]);
        return (r, r.run(r.m.unskippable(canSkip: true)));
      }

      test('it opens again at the first of them', () {
        for (final missing in [3, 5]) {
          final (r, effects) = rest(missing);
          expect(effects, [const TryOpen(7, at: at20)]);
          expect(r.m.takeRetakes(), missing - 1);
          r.run(r.m.opened(7));
          r.run(r.m.progress(7, _s * 21));
          expect(r.m.wait, NetworkWait.none, reason: 'the rest is there');
        }
      });

      test('a source opened again that lacks them too failed: with no '
          'resolver the next entry plays', () {
        final (r, _) = rest(3);
        r.run(r.m.opened(7));
        for (var n = 1; n <= 3; n++) {
          expect(r.run(r.m.gone(7, at: at20, canSkip: true)), [
            SkipSegment.effect,
          ]);
          if (n < 3) r.run(r.m.released(7));
        }
        expect(r.run(r.m.unskippable(canSkip: true)), [
          const ReportFailure(blocked, 1),
          const SkipEntry(7),
        ]);
      });

      test('with a resolver another URL is asked for first', () {
        final (r, effects) = rest(3, resolver: true);
        expect(effects, [const ReportFailure(blocked, 1)]);
        expect(r.fire(), [const TryOpen(7, at: at20)]);
      });

      test('learnt while the cache plays, it opens once that played '
          'out', () {
        final r = _Rig();
        for (var n = 0; n < 2; n++) {
          r.run(r.m.readGone(7, resumeAt: _s * 30));
          r.run(r.m.readResumed(7));
        }
        r.run(r.m.readGone(7, resumeAt: _s * 30));
        expect(r.run(r.m.unskippable(canSkip: true)), isEmpty);
        expect(r.timer, isNull);
        expect(r.run(r.m.gone(7, at: _s * 30, cachedTo: _s * 30)), [
          const TryOpen(7, at: Duration(seconds: 30)),
        ]);
        expect(r.m.takeRetakes(), 2);
      });
    });

    test('held before the core had the question, its answer is awaited', () {
      final r = _Rig();
      r.run(r.m.readGone(7, resumeAt: at20));
      expect(r.run(r.m.gone(7, at: at20)), isEmpty);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      r.run(r.m.released(7));
      r.run(r.m.progress(7, _s * 22));
      expect(r.m.wait, NetworkWait.none);
      expect(r.all.whereType<TryOpen>(), isEmpty);
    });

    test('opened again, it leaves out as many as it takes to play on', () {
      final r = _Rig();
      r.run(r.m.gone(7, at: at20));
      r.runsOut(at20);
      r.run(r.m.opened(7));
      for (var n = 0; n < RecoveryMachine.holes + 3; n++) {
        expect(r.run(r.m.gone(7, at: at20, canSkip: true)), [
          SkipSegment.effect,
        ]);
        r.run(r.m.released(7));
      }
      r.run(r.m.progress(7, _s * 70));
      expect(r.m.wait, NetworkWait.none);
      expect(r.all.whereType<ReportFailure>(), isEmpty);
    });

    test('opened again with nothing for a long while either, it ends the '
        'entry', () {
      final r = _Rig();
      r.run(r.m.gone(7, at: at20));
      r.runsOut(at20);
      r.run(r.m.opened(7));
      expect(r.lastSource(at20), [
        const ReportFailure(blocked, 1),
        const SkipEntry(7),
      ]);
    });

    test('the attempts of an outage before it are no refusals', () {
      final r = _Rig();
      r.run(r.m.held(7, at: at20));
      for (var n = 0; n < 4; n++) {
        expect(r.fire().last, TryHeld.effect);
      }
      r.run(r.m.released(7));
      expect(r.run(r.m.gone(7, at: at20, canSkip: true)), [
        const ReportFailure(blocked, 4),
        SkipSegment.effect,
      ]);
      expect(r.runsOut(at20), [const TryOpen(7, at: at20)]);
    });

    test('a file, with no segments, opens again at once, held or once the '
        'cache played out', () {
      final r = _Rig();
      r.run(r.m.gone(7, at: at20));
      expect(r.run(r.m.unskippable(canSkip: true)), [
        const TryOpen(7, at: at20),
      ]);
      expect(r.m.takeRetakes(), 0);
      r.run(r.m.opened(7));
      r.run(r.m.gone(7, at: at20, canSkip: true));
      expect(r.run(r.m.unskippable(canSkip: true)), [
        const ReportFailure(blocked, 1),
        const SkipEntry(7),
      ]);

      final reads = _Rig();
      reads.run(reads.m.readGone(7, resumeAt: at20));
      expect(reads.run(reads.m.unskippable(canSkip: true)), isEmpty);
      expect(reads.timer, isNull);
      expect(reads.run(reads.m.gone(7, at: at20)), [
        const TryOpen(7, at: at20),
      ]);
    });

    test('a pause between two refusals leaves out no more in all', () {
      for (final first in [true, false]) {
        final r = _Rig();
        r.run(r.m.gone(7, at: at20));
        if (first) r.run(r.m.pause());
        r.run(r.m.released(7));
        if (!first) r.run(r.m.pause());
        expect(r.m.wait, NetworkWait.none);
        expect(r.run(r.m.gone(7, at: at20, paused: true)), isEmpty);
        expect(r.run(r.m.play()), [SkipSegment.effect]);
        expect(r.runsOut(at20, more: RecoveryMachine.holes - 2), [
          const TryOpen(7, at: at20),
        ]);
      }
    });

    test('paused, it is left out at play()', () {
      final r = _Rig();
      expect(r.run(r.m.gone(7, at: at20, paused: true)), isEmpty);
      expect(r.timer, isNull);
      expect(r.run(r.m.play()), [SkipSegment.effect]);
      expect(r.run(r.m.play()), isEmpty);
    });

    test('with a budget of zero it still gets its segment and its fresh '
        'source', () {
      final r = _Rig()..m.giveUpAfter = Duration.zero;
      expect(r.run(r.m.gone(7, at: at20)), [SkipSegment.effect]);
      expect(r.runsOut(at20), [const TryOpen(7, at: at20)]);
      r.run(r.m.opened(7));
      for (var n = 0; n < RecoveryMachine.gap; n++) {
        expect(r.run(r.m.gone(7, at: at20)), [SkipSegment.effect]);
        r.run(r.m.released(7));
      }
      expect(r.run(r.m.gone(7, at: at20)).last, GiveUp.effect);
    });

    test('a seek of the user asks for it again', () {
      final r = _Rig();
      r.run(r.m.readGone(7, resumeAt: _s * 30));
      r.run(r.m.readResumed(7));
      r.run(r.m.seek(_s * 28));
      expect(r.run(r.m.readGone(7, resumeAt: _s * 30)), [SkipSegment.effect]);
    });
  });

  group('a server that is back after an outage', () {
    const at20 = Duration(seconds: 20);

    test('and refuses the URL: a held entry opens again at once', () {
      for (var outage = 1; outage < 12; outage++) {
        final r = _Rig();
        r.run(r.m.held(7, at: at20));
        for (var n = 0; n < outage; n++) {
          r.fire();
          r.run(r.m.held(7, at: at20));
        }
        r.fire();
        expect(r.run(r.m.held(7, at: at20, cause: NetworkCause.blocked)), [
          ReportFailure(NetworkCause.blocked, outage + 1),
          const TryOpen(7, at: at20),
        ]);
        // Refused too, the next ones come as after a first refusal.
        r.run(r.m.openFailed(7, NetworkCause.blocked));
        expect(r.delay, _s * 2);
      }
    });

    test('and is busy: an entry that never played gets all its '
        'attempts', () {
      for (var outage = 1; outage < 6; outage++) {
        final r = _Rig();
        List<RecoveryEffect> fails(NetworkCause cause) =>
            r.run(r.m.openFailed(9, cause, canSkip: true));
        for (var n = 0; n < outage; n++) {
          fails(NetworkCause.network);
          r.fire();
        }
        for (var n = 0; n < 3; n++) {
          expect(
            fails(NetworkCause.server).whereType<SkipEntry>(),
            isEmpty,
            reason: '503 number ${n + 1} after $outage failures',
          );
          r.fire();
        }
        expect(fails(NetworkCause.server).last, const SkipEntry(9));
      }
    });

    test('a source gone in the cache, then a hold of the network: the '
        'attempts go on', () {
      final r = _Rig(resolver: true);
      r.run(r.m.readGone(7, resumeAt: at20));
      expect(r.timer, isNull);
      r.run(r.m.held(7, at: at20));
      expect(r.m.wait.nextRetryAt, isNotNull);
      expect(r.fire(), [TryHeld.effect]);
    });
  });

  group('a budget of zero', () {
    const at20 = Duration(seconds: 20);

    test('an outage is given up at once', () {
      final r = _Rig()..m.giveUpAfter = Duration.zero;
      r.run(r.m.held(7, at: at20));
      expect(r.fire(), [
        const ReportFailure(NetworkCause.network, 0, givenUp: true),
        GiveUp.effect,
      ]);
    });

    test('a refused or gone source still gets a fresh one, with time to '
        'start, and no more', () {
      for (final gone in [true, false]) {
        final r = _Rig(resolver: true)..m.giveUpAfter = Duration.zero;
        List<RecoveryEffect> refused() => r.run(
          gone
              ? r.m.gone(7, at: at20)
              : r.m.held(7, at: at20, cause: NetworkCause.blocked),
        );
        // Found while the cache played, too.
        if (!gone) {
          r.run(r.m.readError(7, resumeAt: at20, cause: NetworkCause.blocked));
          expect(r.fire(), [TryRead.effect]);
        }
        final first = refused();
        expect(first.isEmpty || !gone ? r.fire() : first, [
          const TryOpen(7, at: at20),
        ]);
        r.run(r.m.opened(7));
        expect(r.fire(), isEmpty, reason: 'it fills its cache');
        expect(r.m.wait.phase, NetworkWaitPhase.waiting);
        if (gone) {
          expect(refused(), [SkipSegment.effect]);
        }
        expect((gone ? r.runsOut(at20) : refused()).last, GiveUp.effect);
      }
    });
  });

  group('a source that stays refused, with nothing after it', () {
    const at20 = Duration(seconds: 20);

    // The seconds before each new open, over the budget of five minutes.
    List<int> opens(_Rig r, void Function() refuses) {
      final waits = <int>[];
      var last = r.clock;
      refuses();
      while (!r.all.contains(GiveUp.effect)) {
        if (!r.fire().any((e) => e is TryOpen)) continue;
        waits.add(r.clock.difference(last).inSeconds);
        last = r.clock;
        refuses();
      }
      return waits;
    }

    test('blocked where it stopped, opens ever more rarely', () {
      final r = _Rig();
      expect(
        opens(r, () {
          r.run(r.m.opened(7));
          r.run(r.m.held(7, at: at20, cause: NetworkCause.blocked));
        }),
        [1, 2, 4, 15, 30, 60, 60, 60, 60],
      );
    });

    test('blocked at its open, too', () {
      final r = _Rig();
      expect(opens(r, () => r.run(r.m.openFailed(7, NetworkCause.blocked))), [
        1,
        2,
        4,
        15,
        30,
        60,
        60,
        60,
        60,
      ]);
    });

    test('a page or a certificate in the way keeps the pace', () {
      // It goes with a login elsewhere, and its opens start nothing there.
      final r = _Rig();
      final waits = opens(
        r,
        () => r.run(r.m.openFailed(7, NetworkCause.blocked, inTheWay: true)),
      );
      expect(waits.take(6), [1, 2, 4, 5, 5, 5]);
      expect(waits.skip(3), everyElement(5));
    });

    test('a seek of the user starts the count anew', () {
      final r = _Rig()..m.hasResolver = true;
      r.run(r.m.held(7, at: _s * 10, cause: NetworkCause.blocked));
      for (var n = 0; n < 4; n++) {
        r.run(r.m.openFailed(7, NetworkCause.blocked));
        r.fire();
      }
      r.run(r.m.opened(7));
      r.run(r.m.held(7, at: _s * 10, cause: NetworkCause.blocked));
      expect(r.delay, _s * 30);
      r.run(r.m.seek(_s * 40));
      r.run(r.m.held(7, at: _s * 40, cause: NetworkCause.blocked));
      expect(r.delay, lessThanOrEqualTo(_s * 5));
    });

    test('gone, too: ten sources at most in five minutes', () {
      final r = _Rig()..m.hasResolver = true;
      r.run(r.m.gone(7, at: at20));
      while (!r.all.contains(GiveUp.effect)) {
        r.run(r.m.opened(7));
        while (r.run(r.m.gone(7, at: at20)).contains(SkipSegment.effect)) {
          r.run(r.m.released(7));
        }
        r.fire();
      }
      expect(r.all.whereType<TryOpen>().length, inInclusiveRange(6, 10));
    });

    test('the user is not kept waiting', () {
      for (final call in [
        (RecoveryMachine m) => m.play(),
        (RecoveryMachine m) => m.retry(),
        (RecoveryMachine m) => m.seek(_s * 5),
      ]) {
        final r = _Rig();
        r.run(r.m.openFailed(7, NetworkCause.blocked));
        for (var n = 0; n < 4; n++) {
          r.fire();
          r.run(r.m.openFailed(7, NetworkCause.blocked));
        }
        expect(r.delay, _s * 30);
        expect(r.run(call(r.m)).single, isA<TryOpen>());
      }
    });

    test('read again while the cache plays, it keeps its pace: the open '
        'comes as soon as the sound stops', () {
      final r = _Rig();
      List<RecoveryEffect> refused() =>
          r.m.readError(7, resumeAt: _s * 60, cause: NetworkCause.blocked);
      r.run(refused());
      for (var n = 0; n < 5; n++) {
        r.fire();
        r.run(refused());
        expect(r.delay, lessThanOrEqualTo(_s * 5));
      }
    });
  });

  group('after a sleep longer than the budget', () {
    const at20 = Duration(seconds: 20);

    // Attempts for about 30 s from now, then the give-up.
    void triesOn(_Rig r, List<RecoveryEffect> Function() fails) {
      final woken = r.clock;
      var tries = 0;
      while (!r.all.contains(GiveUp.effect)) {
        final effects = r.fire();
        if (effects.any((e) => e is TryHeld || e is TryOpen)) {
          tries++;
          r.run(fails());
        }
        expect(tries, lessThan(20), reason: 'for ever');
      }
      expect(tries, greaterThanOrEqualTo(4));
      expect(r.clock.difference(woken).inSeconds, inInclusiveRange(28, 32));
    }

    void sleep(_Rig r) => r.clock = r.clock.add(const Duration(minutes: 20));

    test('an attempt in course that fails on waking is not the last', () {
      final r = _Rig();
      List<RecoveryEffect> held() => r.m.held(7, at: at20);
      r.run(held());
      r.fire();
      sleep(r);
      expect(r.run(held()), [const ReportFailure(NetworkCause.network, 1)]);
      triesOn(r, held);
    });

    test('nor is an open, which has no timer', () {
      final r = _Rig();
      List<RecoveryEffect> fails() => r.m.openFailed(7, NetworkCause.network);
      r.run(fails());
      r.fire();
      sleep(r);
      expect(r.run(fails()), [const ReportFailure(NetworkCause.network, 1)]);
      triesOn(r, fails);
    });

    test('nor is the attempt of the app back in the foreground', () {
      final r = _Rig();
      List<RecoveryEffect> held() => r.m.held(7, at: at20);
      r.run(held());
      sleep(r);
      expect(r.run(r.m.wake()), [TryHeld.effect]);
      r.clock = r.clock.add(const Duration(milliseconds: 50));
      r.run(held());
      triesOn(r, held);
    });

    test('nor is one after the clock jumped', () {
      final r = _Rig();
      List<RecoveryEffect> held() => r.m.held(7, at: at20);
      r.run(held());
      r.clock = r.clock.add(const Duration(days: 2000));
      expect(r.fire(), [TryHeld.effect]);
      r.run(held());
      triesOn(r, held);
    });

    test('opens that hang past the budget, with no sleep, do end', () {
      final r = _Rig();
      r.run(r.m.openFailed(7, NetworkCause.network));
      for (var n = 0; n < 20 && !r.all.contains(GiveUp.effect); n++) {
        r.fire();
        r.clock = r.clock.add(const Duration(minutes: 2));
        r.run(r.m.openFailed(7, NetworkCause.network));
      }
      expect(r.all, contains(GiveUp.effect));
    });

    test('each return to the foreground has its own', () {
      final r = _Rig();
      List<RecoveryEffect> held() => r.m.held(7, at: at20);
      r.run(held());
      for (var n = 0; n < 2; n++) {
        sleep(r);
        r.run(r.m.wake());
        r.run(held());
      }
      triesOn(r, held);
    });
  });

  group('a server at another address', () {
    const at20 = Duration(seconds: 20);

    // Held at 20 s, one attempt failed, and the next one just went out.
    _Rig failing({
      NetworkCause cause = NetworkCause.network,
      bool resolver = true,
    }) {
      final r = _Rig();
      r.m.hasResolver = resolver;
      r.run(r.m.held(7, at: at20, cause: cause));
      expect(r.fire(), [TryHeld.effect], reason: 'a blip asks nothing');
      r.fire();
      return r;
    }

    Iterable<AskAddress> asks(_Rig r) => r.all.whereType<AskAddress>();

    test('is asked for once an attempt failed, then ever more rarely', () {
      final r = failing()..m.giveUpAfter = null;
      final start = r.clock;
      final at = [Duration.zero];
      while (at.length < 7) {
        final before = asks(r).length;
        r.fire();
        if (asks(r).length > before) at.add(r.clock.difference(start));
      }
      for (final (n, gap) in [5, 15, 30, 60, 60, 60].indexed) {
        expect(
          (at[n + 1] - at[n]).inSeconds,
          inInclusiveRange(gap, gap + 5),
          reason: 'question ${n + 2} of $at',
        );
      }
    });

    test('an entry that opened again and stops there again goes on with the '
        'same questions', () {
      final r = failing();
      r.m.moved(7);
      r
        ..fire()
        ..fire();
      r.run(r.m.opened(7));
      r.run(r.m.progress(7, at20 + _s ~/ 5));
      expect(r.m.wait, NetworkWait.none);
      r.run(r.m.held(7, at: at20 + _s ~/ 5));
      r.fire();
      expect(asks(r), hasLength(2), reason: 'more than 5 s later');
      r.fire();
      r.fire();
      expect(asks(r), hasLength(2));
    });

    test('is asked for when a server is busy too, not with nobody to '
        'tell', () {
      expect(asks(failing(cause: NetworkCause.server)), hasLength(1));
      expect(asks(failing(resolver: false)), isEmpty);
    });

    test('while the cache plays, is asked for after two failed reads, and '
        'used once the cache played out', () {
      final r = _Rig()..m.hasResolver = true;
      r.run(r.m.readError(7, resumeAt: _s * 30));
      r
        ..fire()
        ..fire();
      expect(asks(r), isEmpty);
      expect(r.fire(), [
        const ReportFailure(NetworkCause.network, 2),
        TryRead.effect,
        AskAddress.effect,
      ]);
      r.m.moved(7);
      // The old address fails: the cache still plays, and the reads go on.
      expect(r.fire().contains(TryRead.effect), isTrue);
      r.run(r.m.readError(7, resumeAt: _s * 30));
      expect(r.all.whereType<TryOpen>(), isEmpty);
      expect(r.timer, isNotNull);
      expect(r.run(r.m.held(7, at: _s * 30)), [
        const TryOpen(7, at: Duration(seconds: 30)),
      ]);
    });

    test('told while the cache plays, is not used when the read goes '
        'on', () {
      final r = _Rig()..m.hasResolver = true;
      r.run(r.m.readError(7, resumeAt: _s * 30));
      r
        ..fire()
        ..fire()
        ..fire();
      r.m.moved(7);
      r.run(r.m.readResumed(7));
      r.run(r.m.cached(7, _s * 60));
      expect(r.m.wait, NetworkWait.none);
      expect(r.all.whereType<TryOpen>(), isEmpty);
    });

    test('is used when an attempt made after the answer fails: the one in '
        'course may have met no network', () {
      final r = failing();
      r.m.moved(7);
      expect(r.fire(), [
        const ReportFailure(NetworkCause.network, 2),
        TryHeld.effect,
      ]);
      expect(r.fire(), [
        const ReportFailure(NetworkCause.network, 3),
        const TryOpen(7, at: at20),
      ]);
      expect(r.timer, isNull);
      expect(r.m.renews(7), isFalse, reason: 'its URL was not refused');
      // Not there either: the next one waits its turn.
      r.run(r.m.openFailed(7, NetworkCause.network));
      expect(r.delay, _s * 5);
    });

    test('is not lost when the old one refuses the URL while the cache '
        'plays: the entry opens once that played out', () {
      final r = _Rig()..m.hasResolver = true;
      const blocked = NetworkCause.blocked;
      r.run(r.m.readError(7, resumeAt: _s * 30));
      r.fire();
      r.m.moved(7);
      r.run(r.m.readError(7, resumeAt: _s * 30, cause: blocked));
      expect(r.run(r.m.held(7, at: _s * 30, cause: blocked)), [
        const TryOpen(7, at: Duration(seconds: 30)),
      ]);
    });

    test('is not used when the old address works again', () {
      final r = failing();
      r.m.moved(7);
      r.run(r.m.released(7));
      expect(r.run(r.m.progress(7, _s * 21)), isEmpty);
      expect(r.m.wait, NetworkWait.none);
      expect(r.all.whereType<TryOpen>(), isEmpty);
      // The next cut starts from nothing.
      r.run(r.m.held(7, at: _s * 60));
      r.fire();
      expect(r.fire().contains(TryHeld.effect), isTrue);
    });

    test('is used when the old server is busy, after the wait it asks '
        'for', () {
      final r = failing(cause: NetworkCause.server);
      r.m.moved(7);
      expect(
        r.run(
          r.m.held(
            7,
            at: at20,
            cause: NetworkCause.server,
            retryAfter: _s * 20,
          ),
        ),
        [const ReportFailure(NetworkCause.server, 2)],
      );
      expect(r.delay, _s * 20);
      expect(r.fire(), [const TryOpen(7, at: at20)]);
    });

    test('is tried at play() when the old one failed while paused', () {
      final r = failing();
      r.m.moved(7);
      r.fire();
      r.run(r.m.pause());
      expect(r.fire(), [const ReportFailure(NetworkCause.network, 3)]);
      expect(r.timer, isNull);
      expect(r.run(r.m.play()), [const TryOpen(7, at: at20)]);
    });

    test('is no news for another entry, nor for one that opens', () {
      final r = failing();
      expect(r.m.moved(8), isFalse);
      expect(r.fire().last, isNot(isA<TryOpen>()));
      final opens = _Rig();
      opens.run(opens.m.openFailed(7, NetworkCause.network));
      expect(opens.m.moved(7), isFalse);
      expect(opens.fire(), [const TryOpen(7)]);
    });
  });

  group('the cause the core tells', () {
    test('a held entry blocked (a signed URL that expired) opens again at '
        'where it stopped', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20, cause: NetworkCause.blocked));
      expect(r.m.wait.cause, NetworkCause.blocked);
      expect(r.fire(), [const TryOpen(7, at: Duration(seconds: 20))]);
      // The open ends with END_FILE or FILE_LOADED: no deadline.
      expect(r.timer, isNull);
      // Refused again: the next attempt opens it again, from the same point.
      expect(r.run(r.m.openFailed(7, NetworkCause.blocked)), [
        const ReportFailure(NetworkCause.blocked, 1),
      ]);
      expect(r.fire(), [const TryOpen(7, at: Duration(seconds: 20))]);
      // It opens: the playback past the point ends the wait.
      r.run(r.m.opened(7));
      r.run(r.m.progress(7, _s * 21));
      expect(r.m.wait, NetworkWait.none);
    });

    test('a held entry of the network or the server reads on from the end '
        'of its cache', () {
      for (final cause in [NetworkCause.network, NetworkCause.server]) {
        final r = _Rig();
        r.run(r.m.held(7, at: _s * 20, cause: cause));
        expect(r.fire(), [TryHeld.effect]);
        expect(r.m.wait.cause, cause);
      }
    });

    test('blocked while the cache still plays, the read is tried first: '
        'the entry opens again only once the core holds it', () {
      final r = _Rig();
      r.run(r.m.readError(7, resumeAt: _s * 30, cause: NetworkCause.blocked));
      expect(r.m.wait.phase, NetworkWaitPhase.reading);
      expect(r.fire(), [TryRead.effect]);
      // The cache ran dry: the core holds it, blocked again.
      expect(r.run(r.m.held(7, at: _s * 30, cause: NetworkCause.blocked)), [
        const ReportFailure(NetworkCause.blocked, 1),
      ]);
      expect(r.fire(), [const TryOpen(7, at: Duration(seconds: 30))]);
    });

    test('a hold of the network after the open again reads on, with no '
        'second open', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20, cause: NetworkCause.blocked));
      expect(r.fire(), [const TryOpen(7, at: Duration(seconds: 20))]);
      r.run(r.m.opened(7));
      // Before it passed the point, the network drops: held, not blocked.
      r.run(r.m.held(7, at: _s * 25));
      expect(r.m.wait.cause, NetworkCause.network);
      final next = r.fire();
      expect(next, [TryHeld.effect]);
    });

    test('the Retry-After of the server delays the next attempt', () {
      final r = _Rig();
      r.run(
        r.m.held(
          7,
          at: _s * 20,
          cause: NetworkCause.server,
          retryAfter: _s * 9,
        ),
      );
      expect(r.delay, _s * 9);
      expect(r.m.wait.nextRetryAt, r.clock.add(_s * 9));
      expect(r.fire(), [TryHeld.effect]);
    });

    test('a Retry-After shorter than the delay changes nothing', () {
      final r = _Rig();
      r.run(r.m.openFailed(9, NetworkCause.server));
      for (var n = 0; n < 2; n++) {
        r.fire();
        r.run(r.m.openFailed(9, NetworkCause.server));
      }
      r.fire();
      // After the third attempt the delay is 5 s.
      expect(
        r.run(r.m.openFailed(9, NetworkCause.server, retryAfter: _s * 2)),
        [const ReportFailure(NetworkCause.server, 3)],
      );
      expect(r.delay, _s * 5);
    });

    test('a Retry-After past the budget gives up when the budget ends', () {
      final r = _Rig()..m.giveUpAfter = _s * 30;
      r.run(r.m.openFailed(9, NetworkCause.server, retryAfter: _s * 3600));
      expect(r.delay, _s * 30);
      expect(r.m.wait.nextRetryAt, isNull, reason: 'no attempt will come');
      expect(r.fire(), [
        const ReportFailure(NetworkCause.server, 0, givenUp: true),
        GiveUp.effect,
      ]);
    });

    test('a Retry-After past what is left of the budget after a failure '
        'gives up when the budget ends', () {
      final r = _Rig()..m.giveUpAfter = _s * 30;
      r.run(r.m.openFailed(9, NetworkCause.server));
      r.fire();
      r.run(r.m.openFailed(9, NetworkCause.server, retryAfter: _s * 3600));
      expect(r.delay, _s * 29);
      expect(r.fire(), contains(GiveUp.effect));
    });

    test('a longer budget set meanwhile waits the whole Retry-After, a '
        'shorter one gives up sooner', () {
      final r = _Rig()..m.giveUpAfter = _s * 30;
      r.run(r.m.openFailed(9, NetworkCause.server, retryAfter: _s * 60));
      r.clock = r.clock.add(_s * 10);
      r.m.giveUpAfter = null;
      r.run(r.m.rebudget());
      expect(r.delay, _s * 50);
      r.m.giveUpAfter = _s * 15;
      r.run(r.m.rebudget());
      expect(r.delay, _s * 5);
      expect(r.fire(), contains(GiveUp.effect));
    });

    test('a refused entry opens again where the output played out to, not '
        'where the core held it', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20, cause: NetworkCause.blocked));
      r.run(r.m.progress(7, _s * 20 + _s ~/ 2));
      expect(r.fire(), [TryOpen(7, at: _s * 20 + _s ~/ 2)]);
    });

    test('with no budget the whole Retry-After is waited', () {
      final r = _Rig()..m.giveUpAfter = null;
      r.run(r.m.openFailed(9, NetworkCause.server, retryAfter: _s * 3600));
      expect(r.delay, _s * 3600);
      expect(r.m.wait.nextRetryAt, isNotNull);
    });
  });

  group('the pause and the play', () {
    test('a second pause, or one with no episode, does nothing', () {
      final r = _Rig();
      expect(r.m.pause(), isEmpty);
      expect(r.m.play(), isEmpty);
      expect(r.m.retry(), isEmpty);
      r.run(r.m.held(7, at: _s * 20));
      expect(r.m.pause(), isNot(isEmpty));
      expect(r.m.pause(), isEmpty);
    });

    test('a timer that fires while paused tries nothing', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      final token = r.timer!.token;
      r.run(r.m.pause());
      expect(r.m.timer(token), isEmpty);
    });

    test('retry() during an attempt waits for its answer', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      expect(r.fire(), [TryHeld.effect]);
      expect(r.run(r.m.retry()), isEmpty, reason: 'one attempt at a time');
      expect(r.run(r.m.play()), isEmpty);
      expect(r.m.wait.attempt, 1);
    });

    test('a seek while paused reads again, and its failure is reported', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.run(r.m.pause());
      r.run(r.m.seek(_s * 30));
      expect(r.m.wait.attempt, 1);
      expect(r.run(r.m.held(7, at: _s * 30)), [
        const ReportFailure(NetworkCause.network, 1),
      ]);
      expect(r.timer, isNull, reason: 'still paused');
    });

    test('a seek while paused that the core never answers fails by its '
        'deadline, and play() then tries again', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.run(r.m.pause());
      r.run(r.m.seek(_s * 30));
      expect(r.fire(), [const ReportFailure(NetworkCause.network, 1)]);
      expect(r.timer, isNull, reason: 'still paused');
      expect(r.run(r.m.play()), [TryHeld.effect]);
    });

    test('a pause during an attempt the core never answers: its deadline '
        'still fails it, and play() then tries again', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      expect(r.fire(), [TryHeld.effect]);
      r.run(r.m.pause());
      expect(r.fire(), [const ReportFailure(NetworkCause.network, 1)]);
      expect(r.run(r.m.play()), [TryHeld.effect]);
      expect(r.m.wait.attempt, 2);
    });

    test('retry() after giving up that the core never answers fails by its '
        'deadline, and retry() then tries again', () {
      final r = _Rig()..m.giveUpAfter = _s * 2;
      r.run(r.m.held(7, at: _s * 20));
      r.fire();
      r.fire();
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      r.m.giveUpAfter = _s * 60;
      expect(r.run(r.m.retry()), [TryHeld.effect]);
      expect(r.fire(), [const ReportFailure(NetworkCause.network, 2)]);
      expect(r.run(r.m.retry()), [TryHeld.effect]);
    });
  });

  group('the playback of what was decoded before the hold', () {
    // The output plays out what the decoder had when the core held the
    // entry: the position passes the point of the hold, and the entry still
    // waits.
    test('does not end the wait while the core holds', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      expect(r.run(r.m.progress(7, _s * 21)), isEmpty);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.delay, _s);
      // The read error the core reports with the hold keeps it a hold.
      r.run(r.m.readError(7, resumeAt: _s * 21));
      expect(r.m.mode, RecoveryMode.held);
      expect(r.fire(), [TryHeld.effect]);
    });

    test('ends it once the core released the entry', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.fire();
      r.run(r.m.released(7));
      r.run(r.m.progress(7, _s * 21));
      expect(r.m.wait, NetworkWait.none);
    });
  });

  group('an answer while paused', () {
    // Paused, no playback can pass the point the entry stopped at: the
    // answer of the core is all there is, and the wait ends with it.
    test('an open given up that retry() opens ends the wait', () {
      final r = _Rig()..m.giveUpAfter = Duration.zero;
      r.run(r.m.openFailed(9, NetworkCause.network));
      r.fire();
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      r.run(r.m.pause());
      expect(r.run(r.m.retry()), isNotEmpty);
      r.m.giveUpAfter = const Duration(minutes: 5);
      r.run(r.m.opened(9));
      expect(r.m.wait, NetworkWait.none);
      expect(r.timer, isNull);
    });

    test('a held entry that a seek reads again ends the wait', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.run(r.m.pause());
      r.run(r.m.seek(_s * 5));
      r.run(r.m.released(7));
      expect(r.m.wait, NetworkWait.none);
    });

    test('a pause after the answer ends the wait', () {
      final r = _Rig();
      r.run(r.m.openFailed(9, NetworkCause.network));
      r.fire();
      r.run(r.m.opened(9));
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      r.run(r.m.pause());
      expect(r.m.wait, NetworkWait.none);
    });

    test('a pause before the answer keeps the wait', () {
      final r = _Rig();
      r.run(r.m.openFailed(9, NetworkCause.network));
      r.fire();
      r.run(r.m.pause());
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
    });
  });

  group('the state published', () {
    test('reading while the cache plays, waiting once held, none after', () {
      final r = _Rig();
      final waits = <NetworkWait>[];
      List<RecoveryEffect> keep(List<RecoveryEffect> e) {
        waits.addAll(e.whereType<PublishWait>().map((p) => p.wait));
        return r.run(e);
      }

      keep(r.m.readError(7, resumeAt: _s * 40));
      keep(r.m.held(7, at: _s * 40));
      keep(r.m.reset());
      expect(waits.map((w) => w.phase), [
        NetworkWaitPhase.reading,
        NetworkWaitPhase.waiting,
        NetworkWaitPhase.none,
      ]);
      expect(waits.first.nextRetryAt, r.clock.add(_s));
      expect(waits.first.cause, NetworkCause.network);
      expect(waits.last, NetworkWait.none);
    });

    test('is published only when it changes', () {
      final r = _Rig();
      final first = r.m.held(7, at: _s * 20);
      expect(first.whereType<PublishWait>(), hasLength(1));
      // The same hold again changes nothing.
      expect(r.m.held(7, at: _s * 20), isEmpty);
      expect(r.m.progress(7, _s * 10), isEmpty, reason: 'not past it');
      expect(r.m.reset().whereType<PublishWait>(), hasLength(1));
      expect(r.m.reset(), isEmpty);
    });

    test('mode and entryId follow the episode', () {
      final r = _Rig();
      expect(r.m.mode, isNull);
      expect(r.m.entryId, isNull);
      r.run(r.m.readError(7, resumeAt: _s * 40));
      expect(r.m.mode, RecoveryMode.read);
      r.run(r.m.held(7, at: _s * 40));
      expect(r.m.mode, RecoveryMode.held);
      expect(r.m.entryId, 7);
      r.run(r.m.openFailed(8, NetworkCause.network));
      expect(r.m.mode, RecoveryMode.open);
      expect(r.m.entryId, 8);
    });
  });

  test('the effects compare and tell themselves by value', () {
    expect(const ScheduleAttempt(_s, 3), const ScheduleAttempt(_s, 3));
    expect(
      const ScheduleAttempt(_s, 3).hashCode,
      const ScheduleAttempt(_s, 3).hashCode,
    );
    expect(const ScheduleAttempt(_s, 3), isNot(const ScheduleAttempt(_s, 4)));
    expect(const TryOpen(9).hashCode, const TryOpen(9).hashCode);
    expect(
      const ReportFailure(NetworkCause.server, 2).hashCode,
      const ReportFailure(NetworkCause.server, 2).hashCode,
    );
    expect(
      const ReportFailure(NetworkCause.server, 2),
      isNot(const ReportFailure(NetworkCause.server, 2, givenUp: true)),
    );
    expect(
      const PublishWait(NetworkWait.none).hashCode,
      const PublishWait(NetworkWait.none).hashCode,
    );
    expect(
      [
        const ScheduleAttempt(_s, 3),
        CancelAttempt.effect,
        TryRead.effect,
        TryHeld.effect,
        const TryOpen(9),
        const ReportFailure(NetworkCause.blocked, 2, givenUp: true),
        GiveUp.effect,
      ].map((e) => e.toString()),
      [
        'ScheduleAttempt(0:00:01.000000, 3)',
        'CancelAttempt',
        'TryRead',
        'TryHeld',
        'TryOpen(9)',
        'ReportFailure(NetworkCause.blocked, 2, givenUp: true)',
        'GiveUp',
      ],
    );
    expect(
      const PublishWait(NetworkWait.none).toString(),
      'PublishWait(${NetworkWait.none})',
    );
  });

  test('the default timer fires once, and not once cancelled', () async {
    var fired = 0;
    defaultRecoveryTimer(Duration.zero, () => fired++);
    final cancel = defaultRecoveryTimer(Duration.zero, () => fired += 10);
    cancel();
    await pumpEventQueue();
    expect(fired, 1);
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

  group('the budget of an entry that stops again at the same place', () {
    // Opens, plays from [from] to [to] and is held there again, until the
    // machine gives up; returns how long it took.
    Duration breaksAt(_Rig r, void Function() again) {
      final start = r.clock;
      r.m.giveUpAfter = const Duration(seconds: 40);
      r.run(r.m.held(7, at: _s * 3, cause: NetworkCause.blocked));
      for (var n = 0; n < 200; n++) {
        if (r.m.wait.phase == NetworkWaitPhase.givenUp) break;
        if (!r.fire().any((e) => e is TryOpen)) continue;
        r.run(r.m.opened(7));
        again();
      }
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      return r.clock.difference(start);
    }

    void plays(_Rig r, int from, int to) {
      for (var ms = from; ms <= to; ms += 100) {
        r.run(r.m.progress(7, Duration(milliseconds: ms)));
        r.clock = r.clock.add(const Duration(milliseconds: 100));
      }
    }

    test('is one, however often it opens', () {
      final r = _Rig();
      final took = breaksAt(r, () {
        plays(r, 2700, 3000);
        r.run(
          r.m.held(
            7,
            at: const Duration(milliseconds: 2980),
            cause: NetworkCause.blocked,
          ),
        );
      });
      expect(took, lessThan(const Duration(seconds: 46)));
    });

    test('is one also when the read stops before the playback', () {
      final r = _Rig();
      final took = breaksAt(r, () {
        r.run(
          r.m.readError(
            7,
            resumeAt: const Duration(milliseconds: 2950),
            cause: NetworkCause.blocked,
          ),
        );
        plays(r, 2700, 2900);
        r.run(
          r.m.held(
            7,
            at: const Duration(milliseconds: 2980),
            cause: NetworkCause.blocked,
          ),
        );
      });
      expect(took, lessThan(const Duration(seconds: 46)));
    });

    test('is one for a wait that began while the cache played', () {
      final r = _Rig()..m.giveUpAfter = const Duration(seconds: 40);
      final start = r.clock;
      // The read stops first, and the hold comes where the cache ends.
      void stops() {
        r.run(r.m.readError(7, resumeAt: _s * 3, cause: NetworkCause.blocked));
        plays(r, 2700, 2900);
        r.run(r.m.held(7, at: _s * 3, cause: NetworkCause.blocked));
      }

      stops();
      for (var n = 0; n < 200; n++) {
        if (r.m.wait.phase == NetworkWaitPhase.givenUp) break;
        if (!r.fire().any((e) => e is TryOpen)) continue;
        r.run(r.m.opened(7));
        stops();
      }
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      expect(r.clock.difference(start), lessThan(const Duration(seconds: 47)));
    });

    test('is given back once it played on for half a minute', () {
      final r = _Rig()..m.giveUpAfter = const Duration(seconds: 40);
      // A radio that drops every 35 s, and starts over from zero.
      for (var n = 0; n < 20; n++) {
        r.run(r.m.held(7, at: _s * 35));
        while (!r.fire().any((e) => e is TryHeld)) {}
        r.run(r.m.unseekable(canReopen: true));
        r.run(r.m.opened(7));
        plays(r, 0, 35000);
        expect(r.m.wait, NetworkWait.none, reason: 'drop $n');
      }
      expect(r.all.whereType<GiveUp>(), isEmpty);
    });
  });

  test('a Retry-After counts for one attempt', () {
    final r = _Rig();
    r.run(r.m.held(7, at: _s * 42, retryAfter: _s * 60));
    expect(r.delay, _s * 60);
    expect(r.fire(), [TryHeld.effect]);
    // No answer by the deadline: the next one goes out at once, with the
    // deadline of its own delay.
    expect(r.fire(), contains(TryHeld.effect));
    expect(r.delay, lessThanOrEqualTo(_s * 5));
  });

  test('a Retry-After told while an attempt waits puts it off', () {
    final r = _Rig();
    // The connection drops and the protocol connects again by itself: the
    // answer to that comes while the first attempt waits.
    r.run(r.m.readError(7, resumeAt: _s * 42));
    expect(r.delay, _s);
    r.run(
      r.m.readError(
        7,
        resumeAt: _s * 42,
        cause: NetworkCause.server,
        retryAfter: _s * 9,
      ),
    );
    expect(r.delay, _s * 9);
    // A shorter one does not bring it forward.
    r.run(r.m.held(7, at: _s * 42, retryAfter: _s * 2));
    expect(r.m.wait.nextRetryAt, r.clock.add(_s * 9));
  });

  test('no next attempt is told while one is in flight', () {
    final r = _Rig();
    r.run(r.m.held(7, at: _s * 42));
    expect(r.m.wait.nextRetryAt, isNotNull);
    r.fire();
    expect(r.m.wait.nextRetryAt, isNull);
  });

  test('a deadline that fires long after a pause (the app slept) tries '
      'nothing', () {
    final r = _Rig();
    r.run(r.m.held(7, at: _s * 20));
    expect(r.fire(), [TryHeld.effect]);
    r.run(r.m.pause());
    r.clock = r.clock.add(const Duration(hours: 1));
    expect(r.fire().whereType<TryHeld>(), isEmpty);
    expect(r.timer, isNull);
  });

  test('the cache that grows does not end the wait of a held entry', () {
    final r = _Rig();
    r.run(r.m.held(7, at: _s * 20));
    r.fire();
    r.run(r.m.released(7));
    r.run(r.m.cached(7, _s * 40));
    expect(r.m.wait.phase, NetworkWaitPhase.waiting);
  });

  group('paused and played again during an attempt that then fails', () {
    test('another attempt comes', () {
      final r = _Rig();
      r.run(r.m.openFailed(7, NetworkCause.network));
      r.fire();
      r.run(r.m.pause());
      r.run(r.m.play());
      r.run(r.m.openFailed(7, NetworkCause.network));
      expect(r.timer, isNotNull);
      expect(r.fire(), [const TryOpen(7)]);
    });

    test('also after the give-up', () {
      final r = _Rig()..m.giveUpAfter = Duration.zero;
      r.run(r.m.openFailed(7, NetworkCause.network));
      r.fire();
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      r.m.giveUpAfter = const Duration(minutes: 5);
      expect(r.run(r.m.play()), [const TryOpen(7)]);
      r.run(r.m.pause());
      r.run(r.m.play());
      r.run(r.m.openFailed(7, NetworkCause.network));
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.fire(), [const TryOpen(7)]);
    });
  });

  group('an entry given up for a server without ranges', () {
    // The core holds it past its first second: no seek reads it again, and
    // to open it from its start would lose the place.
    _Rig givenUp() {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 42));
      expect(r.fire(), [TryHeld.effect]);
      expect(r.run(r.m.unseekable(canReopen: false)), contains(GiveUp.effect));
      expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
      return r;
    }

    test('opens from its start at play()', () {
      final r = givenUp();
      expect(r.run(r.m.play()), [const TryOpen(7)]);
      expect(r.m.wait.phase, NetworkWaitPhase.waiting);
      expect(r.m.mode, RecoveryMode.open);
      expect(r.m.resumeAt, Duration.zero);
    });

    test('opens from its start at retry()', () {
      final r = givenUp();
      expect(r.run(r.m.retry()), [const TryOpen(7)]);
      expect(r.m.resumeAt, Duration.zero);
    });
  });

  test('a live stream that drops every two seconds gives up in the end', () {
    final r = _Rig()..m.giveUpAfter = const Duration(seconds: 40);
    final start = r.clock;
    var drops = 0;
    while (r.m.wait.phase != NetworkWaitPhase.givenUp && drops < 100) {
      drops++;
      r.run(r.m.held(7, at: _s * 2));
      while (r.timer != null &&
          !r.fire().any((e) => e is TryHeld) &&
          r.m.wait.phase != NetworkWaitPhase.givenUp) {}
      if (r.m.wait.phase == NetworkWaitPhase.givenUp) break;
      r.run(r.m.unseekable(canReopen: true));
      r.run(r.m.opened(7));
      for (var ms = 0; ms <= 2000; ms += 100) {
        r.clock = r.clock.add(const Duration(milliseconds: 100));
        r.run(r.m.progress(7, Duration(milliseconds: ms)));
      }
    }
    expect(r.m.wait.phase, NetworkWaitPhase.givenUp);
    expect(r.clock.difference(start), lessThan(const Duration(seconds: 50)));
  });

  group('wake()', () {
    test('tries at once an attempt that waits', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      expect(r.run(r.m.wake()), [TryHeld.effect]);
    });

    test('leaves the attempt in course alone', () {
      final r = _Rig();
      r.run(r.m.held(7, at: _s * 20));
      r.fire();
      expect(r.m.wait.attempt, 1);
      expect(r.m.wake(), isEmpty);
      expect(r.m.wait.attempt, 1);
    });

    test('does nothing while paused, given up, or told to wait', () {
      final paused = _Rig();
      paused.run(paused.m.held(7, at: _s * 20));
      paused.run(paused.m.pause());
      expect(paused.m.wake(), isEmpty);

      final spent = _Rig()..m.giveUpAfter = Duration.zero;
      spent.run(spent.m.openFailed(7, NetworkCause.network));
      spent.fire();
      expect(spent.m.wait.phase, NetworkWaitPhase.givenUp);
      expect(spent.m.wake(), isEmpty);

      final told = _Rig();
      told.run(told.m.held(7, at: _s * 20, retryAfter: _s * 60));
      expect(told.m.wake(), isEmpty);
    });
  });
}
