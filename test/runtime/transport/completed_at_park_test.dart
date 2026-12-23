// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../_helpers/setter_test_helpers.dart';

/// `completed` for the last entry rises when mpv parks (keep-open pauses
/// the core once the audio output has played everything), not when
/// `eof-reached` turns true. With gapless audio mpv reports EOF as soon as
/// the decoder is done, while a whole output buffer is still to be heard.
void main() {
  final fixturePath = '${Directory.current.path}/test/fixtures/sine_5s.flac';

  runtimeSuite(fixturePath: fixturePath, () {
    test('completed waits for the output buffer to play out', () async {
      final player = await buildPlayer();
      addTearDown(player.dispose);
      // A one second output buffer: eof-reached comes about a second
      // before the end is heard.
      await player.setRawProperty('ao-null-buffer', '1');

      DateTime? eofAt;
      final eofSub = player.stream.eofReached.listen((e) {
        if (e) eofAt ??= DateTime.now();
      });
      addTearDown(eofSub.cancel);
      final completed = player.stream.completed
          .firstWhere((c) => c)
          .timeout(const Duration(seconds: 15));

      await openAndWaitForLoad(player, fixturePath);
      await player.seek(const Duration(seconds: 3));
      await player.play();
      await completed;
      final completedAt = DateTime.now();
      final pause = await player.getRawProperty('pause');

      expect(eofAt, isNotNull);
      expect(
        completedAt.difference(eofAt!),
        greaterThan(const Duration(milliseconds: 600)),
        reason: 'completed rose with eof-reached, before the buffer played',
      );
      expect(pause, 'yes', reason: 'completed before the keep-open park');
      expect(
        player.state.playback.position,
        greaterThan(
          player.state.playback.duration - const Duration(milliseconds: 300),
        ),
      );
      await waitUntil(() => !player.state.playback.playing);
      expect(player.state.playback.playWhenReady, isFalse);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('play() in the last buffer does not restart the track', () async {
      final player = await buildPlayer();
      addTearDown(player.dispose);
      await player.setRawProperty('ao-null-buffer', '1');

      await player.open(Media(fixturePath), play: true);
      // mpv reports the core idle once the decoder is done, so `playing`
      // is already false here: the core's own pause tells the drain apart.
      await waitUntil(
        () async =>
            player.state.playback.eofReached &&
            await player.getRawProperty('pause') == 'no',
        timeout: const Duration(seconds: 15),
        reason: 'never saw eof-reached while the buffer still played',
      );
      await player.play();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(
        player.state.playback.position,
        greaterThan(player.state.playback.duration ~/ 2),
        reason: 'play() while still playing went back to the start',
      );
      await player.stream.completed
          .firstWhere((c) => c)
          .timeout(const Duration(seconds: 5));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
