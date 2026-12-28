// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// A limiter starts with as much silence as it holds, 5 ms. Between two
// gapless tracks of another sample format it starts over: that silence stays
// out of the sound (libmpv-r36), rendered by ao=pcm. The input never reaches
// the limit, so the output is the two tracks, late by what the limiter holds.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/effects/impulse_response.dart';
import 'package:test/test.dart';

import '../../_helpers/pcm_render.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

/// 5 ms at 48 kHz, less one.
const _held = 239;

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(36, 'a limiter over a gapless change', () {
      for (final latency in [false, true]) {
        test('of 16 to 24 bits adds no silence, latency $latency', () async {
          final dir = Directory.systemTemp.createTempSync('mak_lim');
          addTearDown(() => dir.deleteSync(recursive: true));
          final player = await buildPlayer();
          addTearDown(player.dispose);
          final rig = PcmRig(player, dir);
          final input = sine(96000, 48000, 440, level: 0.3);
          final a = input.sublist(0, 48000), b = input.sublist(48000);
          final files = [
            rig.write('16.wav', wav([a, a], bits: 16, isFloat: false)),
            rig.write('24.wav', wav([b, b], bits: 24, isFloat: false)),
          ];
          final out = '${dir.path}/out.wav';
          await player.setRawProperty('ao', 'pcm');
          await player.setRawProperty('ao-pcm-file', out);
          await player.setRawProperty('ao-pcm-waveheader', 'yes');
          await player.setRawProperty('audio-format', 'float');
          await player.setGapless(Gapless.weak);
          await player.setAudioEffects([AlimiterEffect(latency: latency)]);
          final done = player.stream.completed
              .firstWhere((c) => c)
              .timeout(const Duration(seconds: 20));
          await player.openAll([
            for (final f in files) Media(f.path),
          ], play: true);
          await done;
          await player.stop();
          await player.setRawProperty('ao', 'null');

          final bytes = File(out).readAsBytesSync();
          final y = wavChannels(bytes, parseImpulseResponseHeader(out, bytes));
          final late = latency ? 0 : _held;
          expect(y[0], hasLength(input.length));
          expect(
            worstError(
              y[0].sublist(late),
              input.sublist(0, input.length - late),
            ),
            lessThan(1e-4),
          );
        }, timeout: const Timeout(Duration(seconds: 60)));
      }
    });
  });
}
