// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The values of the recovery from a network error: NetworkRecovery (the
// setting), NetworkWait (the state) and NetworkError (the error), and
// where they sit in PlayerSettings, NetworkState and PlayerState.

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

void main() {
  group('NetworkRecovery', () {
    test('is on by default and gives up after 5 minutes', () {
      const r = NetworkRecovery();
      expect(r.enabled, isTrue);
      expect(r.giveUpAfter, const Duration(minutes: 5));
    });

    test('off is off, with no budget', () {
      expect(NetworkRecovery.off.enabled, isFalse);
      expect(NetworkRecovery.off.giveUpAfter, isNull);
    });

    test('giveUpAfter null never gives up, and is not off', () {
      const never = NetworkRecovery(giveUpAfter: null);
      expect(never.enabled, isTrue);
      expect(never.giveUpAfter, isNull);
      expect(never, isNot(NetworkRecovery.off));
      expect(never.hashCode, isNot(NetworkRecovery.off.hashCode));
    });

    test('compares by value', () {
      expect(
        const NetworkRecovery(giveUpAfter: Duration(seconds: 30)),
        const NetworkRecovery(giveUpAfter: Duration(seconds: 30)),
      );
      expect(
        const NetworkRecovery(giveUpAfter: Duration(seconds: 30)).hashCode,
        const NetworkRecovery(giveUpAfter: Duration(seconds: 30)).hashCode,
      );
      expect(
        const NetworkRecovery(giveUpAfter: Duration(seconds: 30)),
        isNot(const NetworkRecovery()),
      );
    });

    test('tells itself', () {
      expect(
        const NetworkRecovery().toString(),
        'NetworkRecovery(giveUpAfter: 0:05:00.000000)',
      );
      expect(
        const NetworkRecovery(giveUpAfter: null).toString(),
        'NetworkRecovery(giveUpAfter: null)',
      );
      expect(NetworkRecovery.off.toString(), 'NetworkRecovery.off');
    });

    test('is in PlayerSettings, on by default, and copyWith changes it', () {
      const s = PlayerSettings();
      expect(s.networkRecovery, const NetworkRecovery());
      final off = s.copyWith(networkRecovery: NetworkRecovery.off);
      expect(off.networkRecovery, NetworkRecovery.off);
      expect(off, isNot(s));
      expect(off.copyWith().networkRecovery, NetworkRecovery.off);
      expect(const PlayerState().settings.networkRecovery.enabled, isTrue);
    });
  });

  group('NetworkWait', () {
    test('none is the default: no phase, no attempt, nothing due', () {
      const w = NetworkWait();
      expect(w, NetworkWait.none);
      expect(w.phase, NetworkWaitPhase.none);
      expect(w.attempt, 0);
      expect(w.nextRetryAt, isNull);
      expect(w.cause, isNull);
    });

    test('compares every field', () {
      final at = DateTime.utc(2026, 12, 16, 12);
      NetworkWait w({
        NetworkWaitPhase phase = NetworkWaitPhase.waiting,
        int attempt = 2,
        DateTime? next,
        NetworkCause cause = NetworkCause.network,
      }) => NetworkWait(
        phase: phase,
        attempt: attempt,
        nextRetryAt: next ?? at,
        cause: cause,
      );
      expect(w(), w());
      expect(w().hashCode, w().hashCode);
      expect(w(phase: NetworkWaitPhase.reading), isNot(w()));
      expect(w(attempt: 3), isNot(w()));
      expect(w(next: at.add(const Duration(seconds: 1))), isNot(w()));
      expect(w(cause: NetworkCause.server), isNot(w()));
    });

    test('tells its fields by name', () {
      const w = NetworkWait(
        phase: NetworkWaitPhase.givenUp,
        attempt: 7,
        cause: NetworkCause.blocked,
      );
      expect(
        w.toString(),
        'NetworkWait(phase: givenUp, attempt: 7, nextRetryAt: null, '
        'cause: blocked)',
      );
      expect(
        NetworkWait.none.toString(),
        'NetworkWait(phase: none, attempt: 0, nextRetryAt: null, cause: '
        'null)',
      );
    });

    test('is in NetworkState, none by default, and the flat copyWith of '
        'PlayerState sets it', () {
      expect(const NetworkState().wait, NetworkWait.none);
      const waiting = NetworkWait(
        phase: NetworkWaitPhase.waiting,
        attempt: 1,
        cause: NetworkCause.network,
      );
      final s = const PlayerState().copyWith(wait: waiting);
      expect(s.network.wait, waiting);
      expect(s.copyWith().network.wait, waiting);
      expect(s.copyWith(wait: NetworkWait.none).network.wait, NetworkWait.none);
      expect(s, isNot(const PlayerState()));
    });

    test('the phases and the causes, in their order', () {
      expect(NetworkWaitPhase.values, [
        NetworkWaitPhase.none,
        NetworkWaitPhase.reading,
        NetworkWaitPhase.waiting,
        NetworkWaitPhase.givenUp,
      ]);
      expect(NetworkCause.values, [
        NetworkCause.network,
        NetworkCause.blocked,
        NetworkCause.server,
      ]);
    });
  });

  group('NetworkError', () {
    test('is a PlayerError, not given up by default, with no media', () {
      const e = NetworkError(cause: NetworkCause.network, attempt: 1);
      expect(e, isA<PlayerError>());
      expect(e.givenUp, isFalse);
      expect(e.media, isNull);
    });

    test('tells each cause in its message', () {
      String m(NetworkCause c) => NetworkError(cause: c, attempt: 2).message;
      expect(
        m(NetworkCause.network),
        'Attempt 2 failed: the connection failed',
      );
      expect(
        m(NetworkCause.blocked),
        'Attempt 2 failed: the request was refused',
      );
      expect(m(NetworkCause.server), 'Attempt 2 failed: the server failed');
    });

    test('compares the media of the entry too', () {
      const a = NetworkError(
        cause: NetworkCause.server,
        attempt: 1,
        media: Media('http://h/a.flac'),
      );
      const b = NetworkError(
        cause: NetworkCause.server,
        attempt: 1,
        media: Media('http://h/b.flac'),
      );
      expect(a, isNot(b));
      expect(
        a,
        const NetworkError(
          cause: NetworkCause.server,
          attempt: 1,
          media: Media('http://h/a.flac'),
        ),
      );
      expect(a.hashCode, isNot(b.hashCode));
    });

    test('tells its fields by name', () {
      const e = NetworkError(
        cause: NetworkCause.blocked,
        attempt: 4,
        givenUp: true,
      );
      expect(
        e.toString(),
        'NetworkError(cause: blocked, attempt: 4, givenUp: true, media: null)',
      );
    });
  });
}
