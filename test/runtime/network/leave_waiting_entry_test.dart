// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// A move right after a call that opens the waiting entry again: the server
// refuses at once, so the attempt can fail before the move reaches the core.

import 'dart:async';
import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

void main() {
  final fixture = defaultFixturePath();
  runtimeSuite(fixturePath: fixture, () {
    late String dead;

    setUpAll(() async {
      final closed = await ServerSocket.bind('127.0.0.1', 0);
      dead = 'http://127.0.0.1:${closed.port}/x.wav';
      await closed.close();
    });

    for (final (first, call) in <(String, Future<void> Function(Player))>[
      ('play()', (p) => p.play()),
      ('retry()', (p) => p.retry()),
      ('seek()', (p) => p.seek(const Duration(seconds: 1))),
    ]) {
      for (final (move, to, go)
          in <(String, int, Future<bool> Function(Player))>[
            ('next()', 2, (p) => p.next()),
            ('previous()', 0, (p) => p.previous()),
          ]) {
        test('$first and $move at once leave the entry that waits', () async {
          // The two calls race the attempt: some gaps find it at each step.
          for (final gap in [0, 0, 200, 400, 600, 900, 1500]) {
            final player = await buildPlayer();
            try {
              await player.openAll(
                [Media(fixture), Media(dead), Media(fixture)],
                index: 1,
                play: true,
              );
              await waitUntil(
                () =>
                    player.state.network.wait.phase == NetworkWaitPhase.waiting,
              );
              final called = call(player);
              await Future<void>.delayed(Duration(microseconds: gap));
              expect(await go(player), isTrue, reason: 'after $gap us');
              await called;
              await waitUntil(
                () => player.state.network.wait == NetworkWait.none,
              );
              await barrier(player);
              // A late attempt of the entry it left would move it back.
              await expectStays(
                () async => (
                  await player.getRawProperty('playlist-pos'),
                  player.state.playback.playlist.index,
                  player.state.network.wait,
                ),
                equals(('$to', to, NetworkWait.none)),
                window: const Duration(milliseconds: 100),
                reason: 'after $gap us',
              );
            } finally {
              await player.dispose();
            }
          }
        });
      }
    }
  });
}
