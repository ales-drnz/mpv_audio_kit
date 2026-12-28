// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// With setPrefetchPlaylist on, an entry with its own start and end opens
// ahead and plays that section, also from a server that streams it like a
// transcode, with no ranges and no length (libmpv-r36). Rendered by ao=pcm.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/effects/impulse_response.dart';
import 'package:test/test.dart';

import '../../_helpers/pcm_render.dart';
import '../../_helpers/range_http_server.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

const _rate = 48000;

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(36, 'the prefetch of an entry with a start', () {
      for (final mode in [ServeMode.ranges, ServeMode.chunked]) {
        test('plays its section, ${mode.name}', () async {
          final dir = Directory.systemTemp.createTempSync('mak_start');
          addTearDown(() => dir.deleteSync(recursive: true));
          final a = sine(5 * _rate, _rate, 440, level: 0.3);
          final b = sine(6 * _rate, _rate, 330.7, level: 0.3);
          // About three times the speed it plays at.
          final server = await RangeHttpServer.start(
            {
              'b.wav': wav([b, b], bits: 16, isFloat: false),
            },
            mode: mode,
            bytesPerSecond: 3 * _rate * 4,
          );
          addTearDown(server.close);
          final player = await buildPlayer();
          addTearDown(player.dispose);
          final rig = PcmRig(player, dir);
          final first = rig.write(
            'a.wav',
            wav([a, a], bits: 16, isFloat: false),
          );
          final out = '${dir.path}/out.wav';
          await player.setRawProperty('ao', 'pcm');
          await player.setRawProperty('ao-pcm-file', out);
          await player.setRawProperty('ao-pcm-waveheader', 'yes');
          await player.setRawProperty('audio-format', 'float');
          // The first track is read whole while paused, then the second.
          await player.setRawProperty('cache', 'yes');
          await player.setPrefetchPlaylist(true);
          final states = <PrefetchState>[];
          final sub = player.stream.prefetchState.listen(states.add);
          addTearDown(sub.cancel);
          await player.openAll([
            Media(first.path),
            Media(
              server.url('b.wav'),
              start: const Duration(seconds: 2),
              end: const Duration(seconds: 3),
            ),
          ], play: false);
          await waitUntil(() => states.contains(PrefetchState.loading));
          final done = player.stream.completed
              .firstWhere((c) => c)
              .timeout(const Duration(seconds: 30));
          await player.play();
          await done;
          await player.stop();
          await player.setRawProperty('ao', 'null');

          expect(states, contains(PrefetchState.used));
          final bytes = File(out).readAsBytesSync();
          final y = wavChannels(bytes, parseImpulseResponseHeader(out, bytes));
          expect(y[0], hasLength(a.length + _rate));
          expect(
            worstError(y[0], [...a, ...b.sublist(2 * _rate, 3 * _rate)]),
            lessThan(1e-4),
          );
        }, timeout: const Timeout(Duration(seconds: 60)));
      }
    });
  });
}
