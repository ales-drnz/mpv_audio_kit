// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// What ao=pcm gets from a 16-bit source: the effects work in floating
// point, and the resampler keeps the treble.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/pcm_render.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

/// What is left of [s], in dB of it, without its component at [hz].
double _residual(List<double> s, int rate, double hz) {
  var a = 0.0, b = 0.0;
  for (var i = 0; i < s.length; i++) {
    a += s[i] * math.sin(2 * math.pi * hz * i / rate);
    b += s[i] * math.cos(2 * math.pi * hz * i / rate);
  }
  a *= 2 / s.length;
  b *= 2 / s.length;
  final rest = [
    for (var i = 0; i < s.length; i++)
      s[i] -
          a * math.sin(2 * math.pi * hz * i / rate) -
          b * math.cos(2 * math.pi * hz * i / rate),
  ];
  return db(rms(rest) / rms(s));
}

void main() {
  runtimeSuite(() {
    late Directory dir;
    late Player player;
    late PcmRig rig;
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('mak_float');
      player = await buildPlayer();
      rig = PcmRig(player, dir);
    });
    tearDown(() async {
      await player.dispose();
      dir.deleteSync(recursive: true);
    });

    test('a boost past full scale on 16 bits is not clipped', () async {
      final input = sine(48000 * 2, 48000, 60, level: 0.8);
      final src = rig.write(
        'in.wav',
        wav([input, input], bits: 16, isFloat: false),
      );
      await player.setAudioEffects(const [
        EqualizerEffect(frequency: 60, gain: 6),
      ]);
      final out = (await rig.play(src.path)).channels.first;
      // The second second: the filter has settled.
      final got = out.sublist(48000, 96000);
      expect(rms(got), closeTo(0.8 / math.sqrt2 * 1.9953, 0.01));
      expect(_residual(got, 48000, 60), lessThan(-80));
    });

    test('resampling 44.1 to 48 kHz keeps 18 kHz', () async {
      final input = sine(44100, 44100, 18000, level: 0.5);
      final src = rig.write('in.wav', wav([input, input], rate: 44100));
      await player.setRawProperty('audio-samplerate', '48000');
      final out = await rig.play(src.path);
      expect(out.rate, 48000);
      final got = out.channels.first.sublist(12000, 36000);
      expect(db(rms(got) / (0.5 / math.sqrt2)), greaterThan(-0.5));
    });
  });
}
