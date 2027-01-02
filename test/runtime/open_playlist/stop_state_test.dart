// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

@TestOn('mac-os || linux || windows')
library;

import 'dart:async';
import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

/// Once stop() completes the state tells nothing of the file it closed.
void main() {
  final fixturePath = '${Directory.current.path}/test/fixtures/sine_5s.flac';

  runtimeSuite(fixturePath: fixturePath, () {
    for (final keepPlaylist in [false, true]) {
      test('stop(keepPlaylist: $keepPlaylist) leaves no duration and no path '
          'of the file', () async {
        final player = await buildPlayer();
        addTearDown(player.dispose);
        const times = 50;
        var durations = 0, paths = 0, ends = 0, others = 0;
        // The order of the two is a race: once may pass.
        for (var i = 0; i < times; i++) {
          await player.open(Media(fixturePath), play: false);
          await waitUntil(() => player.state.playback.duration > Duration.zero);
          var ended = false;
          final sub = player.stream.endFile.listen((_) => ended = true);
          await player.stop(keepPlaylist: keepPlaylist);
          if (player.state.playback.duration > Duration.zero) durations++;
          if (player.state.file.path.isNotEmpty) paths++;
          if (!ended) ends++;
          if (player.state.file != const FileState()) others++;
          await waitUntil(
            () =>
                player.state.playback.duration == Duration.zero &&
                player.state.file.path.isEmpty,
          );
          await sub.cancel();
        }
        expect(
          (durations, paths, others),
          (0, 0, 0),
          reason:
              'of $times stops, the old duration was there after $durations, '
              'the old path after $paths, something of the old file after '
              '$others, and the end of the file was still to come after '
              '$ends',
        );
      }, timeout: const Timeout(Duration(seconds: 60)));
    }

    // mpv does not unload a file while a hook holds it.
    group('without a wait and a warning', () {
      late Player player;
      late List<String> log;

      setUp(() async {
        player = await buildPlayer();
        addTearDown(player.dispose);
        log = [];
        player.stream.internalLog.listen((e) => log.add(e.text));
      });

      Future<Duration> stopTime() async {
        final clock = Stopwatch()..start();
        await player.stop();
        return clock.elapsed;
      }

      test('after a second file of the same format', () async {
        await player.openAll([
          Media(fixturePath),
          Media(fixturePath),
        ], play: false);
        await waitUntil(() => player.state.playback.duration > Duration.zero);
        await player.next();
        await waitUntil(
          () =>
              player.state.playback.playlist.index == 1 &&
              player.state.playback.duration > Duration.zero,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        // The whole wait is 500 ms.
        expect((await stopTime()).inMilliseconds, lessThan(400));
        expect(player.state.file, const FileState());
      });

      test('with an A-B loop set before the file', () async {
        await player.setAbLoopA(const Duration(seconds: 1));
        await player.setAbLoopB(const Duration(seconds: 2));
        await player.open(Media(fixturePath), play: false);
        await waitUntil(() => player.state.playback.duration > Duration.zero);
        expect((await stopTime()).inMilliseconds, lessThan(400));
        expect(player.state.file, const FileState());
        expect(player.state.playback.abLoopA, const Duration(seconds: 1));
      });

      // Its output starts as it ends: the pump reads the parameters mpv told
      // the loss of already.
      test('after files of 50 ms', () async {
        final blip = '${Directory.current.path}/test/fixtures/sine_50ms.wav';
        final slow = <int>[];
        for (var i = 0; i < 40; i++) {
          await player.openAll([Media(blip), Media(blip)], play: true);
          await Future<void>.delayed(Duration(milliseconds: i * 10));
          final took = (await stopTime()).inMilliseconds;
          if (took >= 400) slow.add(took);
        }
        expect(slow, isEmpty);
      }, timeout: const Timeout(Duration(seconds: 90)));

      test('while the source resolver runs', () async {
        final asked = Completer<void>(), answer = Completer<String?>();
        addTearDown(answer.complete);
        await player.setSourceResolver((_) {
          asked.complete();
          return answer.future;
        });
        await player.open(Media(fixturePath));
        await asked.future;
        expect(await stopTime(), lessThan(const Duration(milliseconds: 300)));
        expect(log, isEmpty);
      });

      for (final hook in [Hook.load, Hook.unload]) {
        test('awaited in a handler of $hook', () async {
          final took = Completer<Duration>();
          await player.registerHook(hook);
          player.stream.hook.listen((event) async {
            if (!took.isCompleted) took.complete(await stopTime());
            await player.continueHook(event.id);
          });
          await player.open(Media(fixturePath));
          if (hook == Hook.unload) {
            await waitUntil(
              () => player.state.playback.duration > Duration.zero,
            );
            await player.stop();
          }
          expect(
            await took.future,
            lessThan(const Duration(milliseconds: 300)),
          );
          expect(log, isEmpty);
        });
      }
    });
  });
}
