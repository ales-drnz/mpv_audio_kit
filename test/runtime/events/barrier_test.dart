// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// barrier() of test/_helpers/wait_until.dart: once it returns, the change
// of a property set before it has reached the state and the stream.

@TestOn('mac-os || linux || windows')
library;

import 'dart:async';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

void main() {
  runtimeSuite(() {
    test(
      'a property set before the barrier is in the state after it',
      () async {
        final player = await buildPlayer();
        addTearDown(player.dispose);
        final seen = <double>[];
        final sub = player.stream.volume.listen(seen.add);
        addTearDown(sub.cancel);
        final before = player.state.settings;
        // Many rounds: a barrier that returns before the change does so in
        // a part of them only. The write is not awaited, so mpv takes it
        // and the first call of the barrier in one turn, as on a loaded
        // machine.
        for (var round = 0; round < 500; round++) {
          final v = 5.0 + round % 90;
          unawaited(player.setRawProperty('volume', '$v'));
          await barrier(player);
          expect(player.state.settings.volume, v, reason: 'round $round');
          expect(seen.last, v, reason: 'the stream, round $round');
        }
        final after = player.state.settings;
        expect(after.audioClientName, before.audioClientName);
        expect(after.volumeGainMax, before.volumeGainMax);
      },
    );

    test('it leaves the audio output that plays alone', () async {
      final player = await buildPlayer(
        configuration: const PlayerConfiguration(logLevel: LogLevel.info),
      );
      addTearDown(player.dispose);
      // mpv logs a line for each output it opens.
      final opened = <String>[];
      final sub = player.stream.log.listen((e) {
        if (e.text.startsWith('AO: ')) opened.add(e.text);
      });
      addTearDown(sub.cancel);
      await openAndWaitForLoad(player, defaultFixturePath());
      await player.play();
      await waitUntil(() => player.state.playback.playing);
      await waitUntil(() => opened.isNotEmpty);
      await barrier(player);
      // A new output opens on the next turns of mpv's playloop.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(opened, hasLength(1));
    });
  });
}
