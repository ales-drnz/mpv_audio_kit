// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The filter tap follows the playback position, not the chain's writes: a
// FLAC decodes 4608-sample frames (about 104 ms), and the tap still emits
// a new slice on each 33 ms poll while it plays, and none while paused.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

void main() {
  final fixturePath = '${Directory.current.path}/test/fixtures/sine_5s.flac';

  runtimeSuite(fixturePath: fixturePath, () {
    test('a FLAC tap emits a slice per poll while it plays', () async {
      final player = await buildPlayer();
      try {
        await player.setAudioEffects(const [EqualizerEffect()]);
        await openAndWaitForLoad(player, fixturePath);
        final stamps = <Duration>[];
        final sub = player.stream
            .tap(AudioFilter.equalizer, side: TapSide.post)
            .listen((f) {
              stamps.add(f.timestamp);
            });
        try {
          await player.play();
          await waitUntil(() => stamps.isNotEmpty, reason: 'no tap frame');
          final from = stamps.length;
          await Future<void>.delayed(const Duration(seconds: 2));
          final played = stamps.length - from;
          // ignore: avoid_print
          print('tap cadence: $played frames in 2 s');
          // About 60 at 30 Hz; 20 when only the chain's writes count.
          expect(played, greaterThan(35));

          // The first slices are ahead: the tap has too little audio yet to
          // go back to the position, and libmpv gives the newest it has.
          // The position then passes over their stamps, now and then on the
          // very sample of one, so a stamp may come twice in all. From the
          // step back on each slice is later than the one before.
          final back = [
            for (var i = 1; i < stamps.length; i++)
              if (stamps[i] <= stamps[i - 1]) i,
          ];
          expect(
            back,
            hasLength(lessThanOrEqualTo(1)),
            reason: 'a slice repeated, or the tap went back while it played',
          );
          if (back case [final at]) {
            expect(stamps[at], lessThan(stamps[at - 1]), reason: 'repeated');
            expect(at, lessThan(10), reason: 'ahead past the start');
          }

          // Paused, the position stands: the slice is not emitted again.
          await player.pause();
          await Future<void>.delayed(const Duration(milliseconds: 300));
          final paused = stamps.length;
          await expectStays(
            () => stamps.length,
            equals(paused),
            window: const Duration(seconds: 1),
            reason: 'frames while paused',
          );
        } finally {
          await sub.cancel();
        }
      } finally {
        await player.dispose();
      }
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('at 4x the tap reads more often', () async {
      final player = await buildPlayer();
      try {
        await player.setAudioEffects(const [EqualizerEffect()]);
        await player.setLoop(Loop.file);
        await openAndWaitForLoad(player, fixturePath);
        await player.setRate(4);
        var frames = 0;
        final sub = player.stream
            .tap(AudioFilter.equalizer, side: TapSide.post)
            .listen((_) => frames++);
        try {
          await player.play();
          await waitUntil(() => frames > 0, reason: 'no tap frame');
          final from = frames;
          await Future<void>.delayed(const Duration(seconds: 2));
          // ignore: avoid_print
          print('tap cadence at 4x: ${frames - from} frames in 2 s');
          // About 115, a read each 17 ms. A slice is 93 ms of audio, which
          // 4x plays in 23: at the 33 ms of 1x, 60 frames and holes between.
          expect(frames - from, greaterThan(70));
        } finally {
          await sub.cancel();
        }
      } finally {
        await player.dispose();
      }
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
