// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

@TestOn('mac-os')
library;

import 'dart:io' show ProcessInfo;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '_helpers/asset_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  group('dispose mid-playback stress', () {
    testWidgets(
      '2×30 create→play→dispose cycles with real AO stay bounded in RSS',
      (_) async {
        final fixturePath = await materializeFixture('sine_440hz_1s.wav');

        // The first open of the output in a cold app (a simulator just
        // booted: CoreAudio, the AudioUnit) gets 30 s, its time printed;
        // the cycles after it keep 5 s, where a hang is a bug. The log of
        // a cycle at warn and above is printed when it fails.
        Future<void> oneCycle({bool first = false}) async {
          final budget = Duration(seconds: first ? 30 : 5);
          final player = Player();
          final log = <String>[];
          final logs = player.stream.log.listen((e) => log.add('$e'));
          // Listened for before the open: the fixture lasts one second, and
          // on a slow simulator it can be over by the time open() returns, so
          // a listener that came after it never saw it play (check runs
          // 43401914297 and 43622079133 of libmpv-scripts).
          final played = player.stream.playing.firstWhere((p) => p);
          final opened = Stopwatch()..start();
          await player.open(Media(fixturePath), play: true);
          await played.timeout(
            budget,
            onTimeout: () => fail(
              'no playback within ${budget.inSeconds} s of the open: '
              'playing ${player.state.playback.playing}, '
              'completed ${player.state.playback.completed}, '
              'position ${player.state.playback.position}, '
              'output ${player.state.output.audioOutputState}\n'
              'log:\n${log.join('\n')}',
            ),
          );
          if (first) {
            // ignore: avoid_print
            print('[first-play] ${opened.elapsedMilliseconds} ms');
          }
          // The first cycle holds for 500 ms, so that the output is really
          // taking frames when the player goes away.
          await Future<void>.delayed(Duration(milliseconds: first ? 500 : 100));
          await logs.cancel();
          await player.dispose().timeout(const Duration(seconds: 3));
        }

        // Warm-up: dyld cache, libmpv first-init, allocator slab
        // expansion all distort the first few cycles.
        const warmup = 5;
        const cycles = 30;
        for (var i = 0; i < warmup; i++) {
          await oneCycle(first: i == 0);
        }

        // Two windows of the same length: a leak grows both, while a
        // one-off jump of the allocator or of CoreAudio lands in one. On
        // the iOS simulator one window alone swings by about 10 MB.
        final rss = [ProcessInfo.currentRss];
        for (var w = 0; w < 2; w++) {
          for (var i = 0; i < cycles; i++) {
            await oneCycle();
          }
          rss.add(ProcessInfo.currentRss);
        }

        final deltas = [rss[1] - rss[0], rss[2] - rss[1]];
        // ignore: avoid_print
        print(
          '[stress] RSS ${rss.map((r) => r ~/ 1024).join(' → ')} KB '
          '(Δ ${deltas.map((d) => d ~/ 1024).join(' and ')} KB, '
          '$cycles cycles each)',
        );
        // A real per-cycle leak (orphan thread, retained mpv handle) is
        // ~1+ MB per cycle; 15 MB across 30 cycles is generous noise
        // headroom while still catching real growth.
        const limit = 15 * 1024 * 1024;
        expect(
          deltas.every((d) => d >= limit),
          isFalse,
          reason:
              'RSS grew by ${deltas.map((d) => d ~/ 1024).join(' and ')} '
              'KB in two windows of $cycles cycles '
              '(${rss.map((r) => r ~/ 1024).join(' → ')} KB).',
        );
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  });
}
