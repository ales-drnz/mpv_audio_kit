// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Player.withSession runs the whole player on a session in memory: the
// bring-up, a typed write, an event from the core and the teardown, with
// no libmpv.

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/core_events.dart';

import '../../_helpers/fake_mpv.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the bring-up starts the session with the recipe and tracks it',
    () async {
      final session = FakeMpvSession();
      final player = Player.withSession(session);
      await player.initialized;
      final recipe = session.recipe!;
      expect(recipe.preInitOptions['vid'], 'no');
      expect(recipe.observes, isNotEmpty);
      expect(session.lifecycle, ['start', 'track']);
      await player.dispose();
    },
  );

  test(
    'a typed setter writes through the session and the state follows',
    () async {
      final session = FakeMpvSession();
      final player = Player.withSession(session);
      await player.initialized;
      await player.setVolume(42);
      expect(session.properties['options/volume'], '42.0');
      expect(player.state.settings.volume, 42);
      await player.dispose();
    },
  );

  test('a refused write throws and leaves the state', () async {
    final session = FakeMpvSession()
      ..writeRc = (_, _) => -5; // MPV_ERROR_OPTION_ERROR
    final player = Player.withSession(session);
    await player.initialized;
    final before = player.state.settings.volume;
    await expectLater(
      player.setVolume(42),
      throwsA(isA<MpvCommandException>()),
    );
    expect(player.state.settings.volume, before);
    await player.dispose();
  });

  test('a property event of the core reaches the state', () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    session.emit(MpvEventPropertyDouble('volume', 37));
    expect(player.state.settings.volume, 37);
    await player.dispose();
  });

  test('dispose stops the pump, then destroys the core', () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    session.lifecycle.clear();
    await player.dispose();
    expect(session.lifecycle, containsAllInOrder(['stop', 'terminateDestroy']));
    expect(session.lifecycle, contains('untrack'));
  });

  test('a pump that does not confirm its stop leaves the core alive', () async {
    final session = FakeMpvSession()..stopConfirms = false;
    final player = Player.withSession(session);
    await player.initialized;
    await player.dispose();
    expect(session.lifecycle, isNot(contains('terminateDestroy')));
  });

  test('a core that cannot start fails initialized', () async {
    final session = FakeMpvSession()
      ..startError = const PlayerInitException('no core');
    final player = Player.withSession(session);
    await expectLater(player.initialized, throwsA(isA<PlayerInitException>()));
    expect(session.lifecycle, ['start']);
  });

  group('the A-B write during a change of file', () {
    // mpv is still in the change: the expansion says a file is aborting.
    const changing = 'yes|no|a.flac';
    const done = 'no|no|a.flac';

    FakeMpvSession boundary(String Function() answer) =>
        FakeMpvSession()
          ..commandReply = (args) =>
              args.first == 'expand-text' ? (0, answer()) : (0, null);

    int reads(FakeMpvSession s) =>
        s.commands.where((c) => c.first == 'expand-text').length;

    test(
      'waits on the player clock and writes once its 2 s are over',
      () async {
        var now = Duration.zero;
        final session = boundary(() {
          now += const Duration(milliseconds: 500);
          return changing;
        });
        final player = Player.withSession(session, clock: () => now);
        await player.initialized;
        await player.setAbLoopA(const Duration(seconds: 1));
        // 500 ms a read: the fourth read reaches the 2 s.
        expect(reads(session), 4);
        expect(session.properties['ab-loop-a'], '1.000000');
        await player.dispose();
      },
    );

    test('writes at once when mpv is past the change', () async {
      final session = boundary(() => done);
      final player = Player.withSession(session, clock: () => Duration.zero);
      await player.initialized;
      await player.setAbLoopB(const Duration(seconds: 2));
      expect(reads(session), 1);
      expect(session.properties['ab-loop-b'], '2.000000');
      await player.dispose();
    });
  });

  test('an A-B point mpv takes back leaves the state', () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    await player.setAbLoopB(const Duration(seconds: 2));
    expect(player.state.playback.abLoopB, const Duration(seconds: 2));
    session.emit(MpvEventPropertyString('ab-loop-b', 'no'));
    expect(player.state.playback.abLoopB, isNull);
    await player.dispose();
  });

  test('a bundle holds its values at the end, whatever an earlier echo '
      'said meanwhile', () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    await player.setReplayGain(const ReplayGainSettings(preamp: -6));
    session.hold();
    final done = player.setReplayGain(const ReplayGainSettings(preamp: -10));
    await pumpEventQueue();
    // The echo of the first call, sent before the write of the second.
    session.emit(MpvEventPropertyDouble('replaygain-preamp', -6));
    session.release();
    await done;
    expect(player.state.settings.replayGain.preamp, -10);
    await player.dispose();
  });

  group('END_FILE through the player', () {
    const eof = 0, stop = 2, error = 4;
    const loadingFailed = -13; // MPV_ERROR_LOADING_FAILED

    Future<(Player, FakeMpvSession, List<MpvFileEndedEvent>, List<PlayerError>)>
    started() async {
      final session = FakeMpvSession();
      final player = Player.withSession(session);
      await player.initialized;
      final ends = <MpvFileEndedEvent>[];
      final errors = <PlayerError>[];
      player.stream.endFile.listen(ends.add);
      player.stream.error.listen(errors.add);
      session.startFile(1);
      return (player, session, ends, errors);
    }

    test('the end of the last entry completes, with its fields', () async {
      final (player, session, ends, errors) = await started();
      session.endFile(
        1,
        reason: eof,
        lastEntry: true,
        position: 12.5,
        duration: 12.5,
      );
      await pumpEventQueue();
      expect(player.state.playback.completed, isTrue);
      expect(ends.single.reason, MpvEndFileReason.eof);
      expect(ends.single.position, const Duration(milliseconds: 12500));
      expect(errors, isEmpty);
      await player.dispose();
    });

    test('mid playlist the end does not complete', () async {
      final (player, session, ends, _) = await started();
      session.endFile(1, reason: eof);
      await pumpEventQueue();
      expect(player.state.playback.completed, isFalse);
      expect(ends.single.reason, MpvEndFileReason.eof);
      await player.dispose();
    });

    test('a stop is no error and does not complete', () async {
      final (player, session, ends, errors) = await started();
      session.endFile(1, reason: stop, lastEntry: true);
      await pumpEventQueue();
      expect(player.state.playback.completed, isFalse);
      expect(ends.single.reason, MpvEndFileReason.stop);
      expect(errors, isEmpty);
      await player.dispose();
    });

    test('a failed last entry is an error and turns the intent off', () async {
      final (player, session, ends, errors) = await started();
      await player.play();
      session.endFile(1, reason: error, error: loadingFailed, lastEntry: true);
      await pumpEventQueue();
      expect(ends.single.reason, MpvEndFileReason.error);
      expect(ends.single.error, loadingFailed);
      final failure = errors.whereType<EndFileError>().single;
      expect(failure.code, loadingFailed);
      expect(player.state.playback.playWhenReady, isFalse);
      await player.dispose();
    });

    test('a read error reaches the event and the state', () async {
      final (player, session, ends, _) = await started();
      session.endFile(1, reason: eof, readError: true, skippedSegments: 2);
      await pumpEventQueue();
      expect(ends.single.readError, isTrue);
      expect(ends.single.skippedSegments, 2);
      await player.dispose();
    });
  });

  test('a shutdown of the core closes the session to every request', () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    session.lifecycle.clear();
    session.emit(MpvEventShutdown());
    await pumpEventQueue();
    expect(session.lifecycle, contains('close'));
    expect(player.state.playback.playing, isFalse);
    await player.dispose();
  });
}
