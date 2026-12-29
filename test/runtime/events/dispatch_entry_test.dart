// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The entry of the event pump (player_dispatch.part.dart), fed through
// debugDispatchEvent where the event isolate feeds it: an mpv log line
// reaches the log and, at error and fatal, the errors; a shutdown of the
// core closes the session, so a later read is answered at once with
// nothing; a branch that throws is caught and logged, and the next event
// still goes through. In the selection of tool/mutation/hot_files.xml.

@TestOn('mac-os || linux || windows')
library;

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/event_loop/core_events.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

void main() {
  runtimeSuite(() {
    test('an mpv log line reaches the log, and the errors at error and '
        'fatal only', () async {
      final player = await buildPlayer();
      addTearDown(player.dispose);
      final logs = <MpvLogEntry>[];
      final errors = <LogError>[];
      final subs = [
        player.stream.log.listen(logs.add),
        player.stream.error.listen((e) {
          if (e is LogError && e.prefix == 'probe') errors.add(e);
        }),
      ];
      addTearDown(() => Future.wait(subs.map((s) => s.cancel())));
      for (final level in ['info', 'warn', 'error', 'fatal']) {
        player.debugDispatchEvent(MpvEventLog('probe', level, 'at $level'));
      }
      await barrier(player);
      expect(
        [
          for (final e in logs)
            if (e.prefix == 'probe') (e.level, e.text),
        ],
        [
          (LogLevel.info, 'at info'),
          (LogLevel.warn, 'at warn'),
          (LogLevel.error, 'at error'),
          (LogLevel.fatal, 'at fatal'),
        ],
      );
      expect(
        [for (final e in errors) (e.level, e.text)],
        [(LogLevel.error, 'at error'), (LogLevel.fatal, 'at fatal')],
      );
    });

    test('a shutdown of the core closes the session: a later read is '
        'answered with nothing', () async {
      final player = await buildPlayer();
      addTearDown(player.dispose);
      await player.setVolume(0);
      await player.setLoop(Loop.file);
      await openAndWaitForLoad(player, defaultFixturePath());
      await player.play();
      await waitUntil(
        () => player.state.playback.playing,
        reason: 'the file never played',
      );
      expect(await player.getRawProperty('pid'), isNotNull);
      player.debugDispatchEvent(MpvEventShutdown());
      expect(player.state.playback.playing, isFalse, reason: 'still playing');
      expect(
        await player.getRawProperty('pid').timeout(const Duration(seconds: 5)),
        isNull,
        reason: 'the core still answered after its shutdown',
      );
    });

    test('a branch that throws is logged, and the next event goes '
        'through', () async {
      final player = await buildPlayer(allowUnhandled: true);
      addTearDown(player.dispose);
      final internal = <MpvLogEntry>[];
      final logs = <MpvLogEntry>[];
      final subs = [
        player.stream.internalLog.listen(internal.add),
        player.stream.log.listen(logs.add),
      ];
      addTearDown(() => Future.wait(subs.map((s) => s.cancel())));
      // volume is a double: a string for it throws in the registry.
      player
        ..debugDispatchEvent(MpvEventPropertyString('volume', 'loud'))
        ..debugDispatchEvent(MpvEventLog('probe', 'info', 'after'));
      await barrier(player);
      expect(
        internal.where(
          (e) =>
              e.level == LogLevel.warn &&
              e.text.startsWith('Unhandled error while handling'),
        ),
        hasLength(1),
      );
      expect(logs.where((e) => e.prefix == 'probe').map((e) => e.text), [
        'after',
      ]);
    });
  });
}
