// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Player.withSession runs the whole player on a session in memory: the
// bring-up, a typed write, an event from the core and the teardown, with
// no libmpv.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/event_loop/core_events.dart';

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

  test('stream.exclusiveOutput follows the device, as the state', () async {
    final session = FakeMpvSession();
    final player = Player.withSession(session);
    await player.initialized;
    final seen = <ExclusiveOutput>[];
    player.stream.exclusiveOutput.skip(1).listen(seen.add);
    for (final value in ['active', 'active', 'in-use', 'off']) {
      session.emit(MpvEventPropertyString('audio-exclusive-state', value));
      await pumpEventQueue();
      expect(
        player.state.output.exclusive,
        ExclusiveOutput.values.firstWhere((s) => s.mpvValue == value),
      );
    }
    // Once for each change.
    expect(seen, [
      ExclusiveOutput.active,
      ExclusiveOutput.inUse,
      ExclusiveOutput.off,
    ]);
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

  group('setLoop', () {
    late FakeMpvSession session;
    late Player player;
    late List<Loop> seen;

    setUp(() async {
      session = FakeMpvSession();
      player = Player.withSession(session);
      await player.initialized;
      seen = [];
      player.stream.loop.skip(1).listen(seen.add);
    });
    tearDown(() => player.dispose());

    void echo(String name, String value) =>
        session.emit(MpvEventPropertyString(name, value));

    test('an echo of the mode before shows it no more', () async {
      await player.setLoop(Loop.playlist);
      session.hold();
      final done = player.setLoop(Loop.file);
      await pumpEventQueue();
      // mpv sends the changes in the order they were observed, not in the
      // order they were made: loop-playlist is still the one of before.
      session.releaseNext();
      await pumpEventQueue();
      echo('loop-file', 'inf');
      echo('loop-playlist', 'inf');
      await pumpEventQueue();
      session.release();
      await done;
      echo('loop-playlist', 'no');
      await pumpEventQueue();
      expect(seen, [Loop.playlist, Loop.file]);
    });

    test('from file to playlist shows no mode in between', () async {
      await player.setLoop(Loop.file);
      session.hold();
      final done = player.setLoop(Loop.playlist);
      await pumpEventQueue();
      session.releaseNext();
      await pumpEventQueue();
      echo('loop-playlist', 'inf');
      session.release();
      await done;
      echo('loop-file', 'no');
      await pumpEventQueue();
      expect(seen, [Loop.file, Loop.playlist]);
    });

    test('two calls with no await end on the second one', () async {
      session.hold();
      final both = [player.setLoop(Loop.playlist), player.setLoop(Loop.file)];
      for (var i = 0; i < 6; i++) {
        await pumpEventQueue();
        session.releaseNext();
      }
      session.release();
      await Future.wait(both);
      expect(session.properties['loop-file'], 'inf');
      expect(session.properties['loop-playlist'], 'no');
      expect(player.state.playback.loop, Loop.file);
    });

    test('a refused call leaves mpv, the state and the next call', () async {
      await player.setLoop(Loop.playlist);
      session.writeRc = (name, value) =>
          name == 'loop-playlist' && value == 'no' ? -7 : 0;
      final refused = player.setLoop(Loop.file);
      final next = player.setLoop(Loop.playlist);
      await expectLater(refused, throwsA(isA<MpvCommandException>()));
      await next;
      expect(session.properties['loop-file'], 'no');
      expect(session.properties['loop-playlist'], 'inf');
      expect(player.state.playback.loop, Loop.playlist);
      expect(seen, [Loop.playlist]);
    });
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
      session.reads['idle-active'] = (0, 'yes');
      session.endFile(1, reason: error, error: loadingFailed, lastEntry: true);
      await pumpEventQueue();
      expect(ends.single.reason, MpvEndFileReason.error);
      expect(ends.single.error, loadingFailed);
      final failure = errors.whereType<EndFileError>().single;
      expect(failure.code, loadingFailed);
      expect(player.state.playback.playWhenReady, isFalse);
      await player.dispose();
    });

    for (final (told, inFlight) in [('during', true), ('after', false)]) {
      test('a failure told $told the open that replaced the entry leaves the '
          'intent to that open', () async {
        final (player, session, _, _) = await started();
        await player.play();
        if (inFlight) session.hold();
        final opening = player.open(const Media('/tmp/next.wav'), play: true);
        await pumpEventQueue();
        if (!inFlight) await opening;
        session.endFile(
          1,
          reason: error,
          error: loadingFailed,
          lastEntry: true,
        );
        session.emit(MpvEventPropertyInt('idle-active', 1));
        session.reads['idle-active'] = (0, 'no');
        await pumpEventQueue();
        session.release();
        await opening;
        await pumpEventQueue();
        expect(player.state.playback.playWhenReady, isTrue);
        await player.dispose();
      });
    }

    test('a read error reaches the event and the state', () async {
      final (player, session, ends, _) = await started();
      session.endFile(1, reason: eof, readError: true, skippedSegments: 2);
      await pumpEventQueue();
      expect(ends.single.readError, isTrue);
      expect(ends.single.skippedSegments, 2);
      await player.dispose();
    });
  });

  group('stop() completes', () {
    late FakeMpvSession session;
    late Player player;
    late List<String> told;
    late List<MpvLogEntry> log;

    setUp(() async {
      session = FakeMpvSession()..unloads = false;
      player = Player.withSession(session);
      await player.initialized;
      told = [];
      log = [];
      player.stream.endFile.listen((_) => told.add('endFile'));
      player.stream.internalLog.listen(log.add);
    });
    tearDown(() => player.dispose());

    void plays() {
      session.startFile(1);
      session.emit(MpvEventPropertyString('path', '/a.flac'));
      session.emit(MpvEventPropertyDouble('duration', 5));
    }

    Future<void> stops({bool keepPlaylist = false}) async {
      unawaited(
        player.stop(keepPlaylist: keepPlaylist).then((_) => told.add('stop')),
      );
      await pumpEventQueue();
      expect(session.commands.last.first, 'stop');
    }

    for (final keep in [false, true]) {
      for (final order in [
        ['path', 'duration'],
        ['duration', 'path'],
      ]) {
        test('after endFile and the loss of $order, '
            'keepPlaylist: $keep', () async {
          plays();
          await stops(keepPlaylist: keep);
          session.endFile(1, reason: 2);
          await pumpEventQueue();
          expect(told, ['endFile']);
          session.emit(MpvEventPropertyUnavailable(order.first));
          await pumpEventQueue();
          expect(told, ['endFile']);
          session.emit(MpvEventPropertyUnavailable(order.last));
          await pumpEventQueue();
          expect(told, ['endFile', 'stop']);
          expect(player.state.file.path, isEmpty);
          expect(player.state.playback.duration, Duration.zero);
        });
      }
    }

    test('at once on an idle core, which sends no END_FILE', () async {
      await stops();
      expect(told, ['stop']);
    });

    test('for two calls on the same file together', () async {
      plays();
      await stops();
      await stops(keepPlaylist: true);
      expect(told, isEmpty);
      session.endFile(1, reason: 2);
      session.emit(MpvEventPropertyUnavailable('path'));
      session.emit(MpvEventPropertyUnavailable('duration'));
      await pumpEventQueue();
      expect(told, ['endFile', 'stop', 'stop']);
    });

    test('when an open() called meanwhile takes the state', () async {
      plays();
      await stops();
      session.hold();
      final opening = player.open(const Media('/b.flac'));
      await pumpEventQueue();
      expect(told, ['stop']);
      session.release();
      await opening;
    });

    test('when another file starts', () async {
      plays();
      await stops(keepPlaylist: true);
      session.startFile(2);
      await pumpEventQueue();
      expect(told, ['stop']);
    });

    test('when another file started before the stop was through', () async {
      plays();
      // The stop reads the playlist after the answer of mpv.
      final read = Completer<void>();
      session.beforeRead = (name) => name == 'playlist' ? read.future : null;
      await stops();
      session.endFile(1, reason: 2);
      session.startFile(2);
      read.complete();
      await pumpEventQueue();
      expect(told, ['endFile', 'stop']);
    });

    for (final hook in [Hook.load, Hook.unload]) {
      test('at once while $hook holds the core', () async {
        await player.registerHook(hook);
        plays();
        session.emit(MpvEventHookFired(7, hook.mpvValue));
        await stops();
        expect(told, ['stop']);
      });
    }

    test('when the unload comes to a hook', () async {
      await player.registerHook(Hook.unload);
      plays();
      await stops();
      expect(told, isEmpty);
      session.emit(MpvEventHookFired(7, Hook.unload.mpvValue));
      await pumpEventQueue();
      expect(told, ['stop']);
    });

    test('after the unload, with the hook of a prefetch pending', () async {
      await player.registerHook(Hook.prefetch);
      plays();
      session.emit(MpvEventHookFired(7, Hook.prefetch.mpvValue));
      await stops();
      expect(told, isEmpty);
      session.endFile(1, reason: 2);
      session.emit(MpvEventPropertyUnavailable('path'));
      session.emit(MpvEventPropertyUnavailable('duration'));
      await pumpEventQueue();
      expect(told, ['endFile', 'stop']);
    });

    for (final (name, value) in [
      ('filename', MpvEventPropertyString('filename', 'a.flac')),
      ('file-size', MpvEventPropertyInt('file-size', 9)),
      ('percent-pos', MpvEventPropertyDouble('percent-pos', 50)),
    ]) {
      test('after the loss of $name, the last to go', () async {
        plays();
        session.emit(value);
        await stops();
        session.endFile(1, reason: 2);
        session.emit(MpvEventPropertyUnavailable('path'));
        session.emit(MpvEventPropertyUnavailable('duration'));
        await pumpEventQueue();
        expect(told, ['endFile']);
        session.emit(MpvEventPropertyUnavailable(name));
        await pumpEventQueue();
        expect(told, ['endFile', 'stop']);
      });
    }

    test('when the player is disposed', () async {
      plays();
      await stops();
      await player.dispose();
      expect(told, ['stop']);
    });

    test('when the core shuts down', () async {
      plays();
      await stops();
      session.emit(MpvEventShutdown());
      await pumpEventQueue();
      expect(told, ['stop']);
    });

    test('also when mpv never unloads the file', () async {
      plays();
      await player.stop();
      expect(log, isEmpty);
    });

    test('and next() does not wait for it', () async {
      List<Map<String, Object>> entries({required bool current}) => [
        {'filename': '/a.flac', 'id': 1, if (current) 'current': true},
        {'filename': '/b.flac', 'id': 2},
      ];
      session.reads['idle-active'] = (0, 'yes');
      session.reads['playlist'] = (0, entries(current: true));
      session.commandReply = (args) {
        if (args.first == 'stop') {
          session.reads['playlist'] = (0, entries(current: false));
        }
        return (0, null);
      };
      plays();
      unawaited(player.stop(keepPlaylist: true).then((_) => told.add('stop')));
      await player.next();
      expect(told, isEmpty);
      expect(player.state.playback.playlist.index, 1);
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
