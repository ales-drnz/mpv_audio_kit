// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// A limiter holds 5 ms of audio. Turned off during playback, it plays them
// (libmpv-r34), rendered by ao=pcm: the output is the input, sample by
// sample, since the input never reaches the limit.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/effects/impulse_response.dart';
import 'package:test/test.dart';

import '../../_helpers/pcm_render.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(34, 'a limiter turned off', () {
      test('plays the samples it holds', () async {
        final dir = Directory.systemTemp.createTempSync('mak_lim');
        addTearDown(() => dir.deleteSync(recursive: true));
        final player = await buildPlayer();
        addTearDown(player.dispose);
        final rig = PcmRig(player, dir);
        final input = sine(96000, 48000, 440, level: 0.3);
        final src = rig.write('in.wav', wav([input, input]));
        final out = '${dir.path}/out.wav';
        await player.setRawProperty('ao', 'pcm');
        await player.setRawProperty('ao-pcm-file', out);
        await player.setRawProperty('ao-pcm-waveheader', 'yes');
        await player.setRawProperty('audio-format', 'float');
        await player.setAudioEffects(const [AlimiterEffect(latency: true)]);

        // Paused, so that the change always comes at the same point.
        final ready = player.stream.audioOutParams
            .firstWhere((p) => p.sampleRate != null)
            .timeout(const Duration(seconds: 20));
        await player.open(Media(src.path), play: false);
        await ready;
        final done = player.stream.completed
            .firstWhere((c) => c)
            .timeout(const Duration(seconds: 20));
        await player.setAudioEffects(const []);
        await player.play();
        await done;
        await player.stop();
        await player.setRawProperty('ao', 'null');

        final bytes = File(out).readAsBytesSync();
        final List<Float64List> y = wavChannels(
          bytes,
          parseImpulseResponseHeader(out, bytes),
        );
        expect(y[0], hasLength(input.length));
        expect(worstError(y[0], input), lessThan(1e-4));
      }, timeout: const Timeout(Duration(seconds: 60)));
    });
  });
}
