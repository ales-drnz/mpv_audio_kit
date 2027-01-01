// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The end of the last track: mpv is idle once it is decoded, 0.2 to 0.4 s
// before the output has played it, and the streams of the audio go on until
// then.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

/// Within a poll and a piece of the output's audio of the end of the file,
/// which lasts 1 s: the tail is the same whatever comes before it.
final _nearEnd = greaterThan(const Duration(milliseconds: 880));

/// The timestamps [stream] gives after the core went idle at the end of the
/// file, until it is completed.
Future<List<Duration>> _tail(
  Player player,
  String path,
  Stream<PcmFrame> Function() stream,
) async {
  await openAndWaitForLoad(player, path);
  final tail = <Duration>[];
  var ending = false;
  var completed = false;
  final subs = [
    stream().listen((f) {
      if (ending) tail.add(f.timestamp);
    }),
    player.stream.playing.listen((playing) => ending = !playing),
    player.stream.completed.listen((c) => completed = c),
  ];
  try {
    await player.play();
    await waitUntil(
      () => completed,
      timeout: const Duration(seconds: 10),
      reason: 'the file never ended',
    );
  } finally {
    for (final sub in subs) {
      await sub.cancel();
    }
  }
  return tail;
}

void main() {
  final fixturePath =
      '${Directory.current.path}/test/fixtures/sine_stereo_1s.flac';

  runtimeSuite(fixturePath: fixturePath, () {
    late Player player;
    setUp(() async => player = await buildPlayer());
    tearDown(() => player.dispose());

    test('the PCM of the output comes to the end of the last track', () async {
      final tail = await _tail(player, fixturePath, () => player.stream.pcm);
      expect(tail, isNotEmpty, reason: 'nothing once the core was idle');
      expect(tail.last, _nearEnd);
    }, timeout: const Timeout(Duration(seconds: 30)));

    libmpvReleaseGroup(32, 'the tap', () {
      test('walks to the end of the last track with the output', () async {
        await player.setAudioEffects(const [EqualizerEffect()]);
        final tail = await _tail(
          player,
          fixturePath,
          () => player.stream.tap(AudioFilter.equalizer, side: TapSide.pre),
        );
        // At 30 Hz the 0.3 s of the tail are about 9 slices; without the
        // patch of libmpv one, the last of the track, as the tail begins.
        expect(tail.length, greaterThan(3), reason: '$tail');
        expect(tail.last, _nearEnd);
        for (var i = 1; i < tail.length; i++) {
          expect(tail[i], greaterThan(tail[i - 1]), reason: '$tail');
        }
      }, timeout: const Timeout(Duration(seconds: 30)));
    });
  });
}
