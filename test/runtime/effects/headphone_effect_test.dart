// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// HeadphoneEffect through libmpv-r29 (amovie, aresample, aformat,
// headphone in a lavfi graph), rendered by ao=pcm and compared sample by
// sample. FFmpeg scales each HRIR by gain - 3 dB per channel of the input
// and sends the LFE to both ears with lfe on top: the tests hold it to
// those levels, to the order of the map and of the channel pairs, and to
// the rate of the HRIRs.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/pcm_render.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../_helpers/wav_builder.dart';

/// The linear gain of [db].
double lin(double db) => math.pow(10, db / 20).toDouble();

const front = [HeadphoneSpeaker.frontLeft, HeadphoneSpeaker.frontRight];

const surround = [
  HeadphoneSpeaker.frontLeft,
  HeadphoneSpeaker.frontRight,
  HeadphoneSpeaker.frontCenter,
  HeadphoneSpeaker.lowFrequency,
  HeadphoneSpeaker.backLeft,
  HeadphoneSpeaker.backRight,
];

void main() {
  runtimeSuite(() {
    libmpvReleaseGroup(29, 'HeadphoneEffect', () {
      late Directory dir;
      late Player player;
      late PcmRig rig;

      setUp(() async {
        dir = Directory.systemTemp.createTempSync('mak_hp');
        player = await buildPlayer();
        rig = PcmRig(player, dir);
      });

      tearDown(() async {
        await player.dispose();
        dir.deleteSync(recursive: true);
      });

      const timeout = Timeout(Duration(seconds: 60));
      final silent = List<double>.filled(256, 0);

      test('each speaker reaches the ears of its HRIR, 6 dB down', () async {
        final l = noise(48000);
        final r = noise(48000, seed: 9);
        // FL to the left ear only, FR to the right ear, 10 samples late
        // and at half the level.
        final fl = await rig.irOf([dirac(256), silent], name: 'fl.wav');
        final fr = await rig.irOf([
          silent,
          dirac(256, at: 10, gain: 0.5),
        ], name: 'fr.wav');
        final y = await rig.render(
          [l, r],
          [
            HeadphoneEffect(map: front, hrirs: [fl, fr]),
          ],
        );
        expect(y.rate, 48000);
        expect(y.channels, hasLength(2));
        expect(worstError(y.channels[0], l, gain: lin(-6)), lessThan(1e-5));
        final right = y.channels[1].sublist(10);
        expect(
          worstError(right, r.sublist(0, r.length - 10), gain: 0.5 * lin(-6)),
          lessThan(1e-5),
        );
      }, timeout: timeout);

      test('the map pairs each HRIR with a speaker by name', () async {
        final l = noise(24000);
        final r = noise(24000, seed: 9);
        // FL to the left ear, FR to the right one at a quarter.
        final fl = await rig.irOf([dirac(256), silent], name: 'fl.wav');
        final fr = await rig.irOf([
          silent,
          dirac(256, gain: 0.25),
        ], name: 'fr.wav');
        final swapped = await rig.render(
          [l, r],
          [
            HeadphoneEffect(map: front.reversed.toList(), hrirs: [fr, fl]),
          ],
        );
        // The audio is FL, FR whatever the order of the map.
        expect(
          worstError(swapped.channels[0], l, gain: lin(-6)),
          lessThan(1e-5),
        );
        expect(
          worstError(swapped.channels[1], r, gain: 0.25 * lin(-6)),
          lessThan(1e-5),
        );
      }, timeout: timeout);

      test('one multichannel file holds the pairs in the map order', () async {
        final l = noise(48000);
        final r = noise(48000, seed: 9);
        // FL: left ear 1, right ear 0. FR: left ear 0.25, right ear 1.
        final both = await rig.irOf([
          dirac(256),
          silent,
          dirac(256, gain: 0.25),
          dirac(256),
        ], name: 'both.wav');
        final y = await rig.render(
          [l, r],
          [
            HeadphoneEffect(
              map: front,
              hrirs: [both],
              format: HeadphoneHrirFormat.multichannel,
              gainDb: 6,
            ),
          ],
        );
        final wantL = [for (var i = 0; i < l.length; i++) l[i] + 0.25 * r[i]];
        expect(worstError(y.channels[0], wantL), lessThan(1e-5));
        expect(worstError(y.channels[1], r), lessThan(1e-5));
      }, timeout: timeout);

      test('5.1 goes to two ears, the LFE to both with its gain', () async {
        final lfe = noise(48000);
        final input = [
          for (var c = 0; c < 6; c++)
            c == 3 ? lfe : List<double>.filled(48000, 0),
        ];
        final hrirs = [
          for (var c = 0; c < 6; c++)
            await rig.irOf([dirac(256), dirac(256)], name: 'h$c.wav'),
        ];
        final y = await rig.render(input, [
          HeadphoneEffect(map: surround, hrirs: hrirs, lfeGainDb: 6),
        ]);
        expect(y.channels, hasLength(2));
        // 6 channels: -18 dB, the LFE +6 on top.
        for (final ear in y.channels) {
          expect(worstError(ear, lfe, gain: lin(-12)), lessThan(1e-5));
        }
      }, timeout: timeout);

      test(
        'the time domain gives the frequency domain, gainDb on top',
        () async {
          final l = noise(24000);
          final r = noise(24000, seed: 9);
          final fl = await rig.irOf([
            dirac(128, at: 3),
            dirac(128, at: 7, gain: 0.3),
          ], name: 'fl.wav');
          final fr = await rig.irOf([
            dirac(128, at: 7, gain: 0.3),
            dirac(128, at: 3),
          ], name: 'fr.wav');
          HeadphoneEffect stage(HeadphoneProcessing p) => HeadphoneEffect(
            map: front,
            hrirs: [fl, fr],
            gainDb: -4,
            processing: p,
          );
          final freq = await rig.render(
            [l, r],
            [stage(HeadphoneProcessing.frequency)],
          );
          final time = await rig.render(
            [l, r],
            [stage(HeadphoneProcessing.time)],
          );
          // Left ear: L 3 samples late, R 7 late at 0.3; then 6 + 4 dB down.
          final g = lin(-10);
          final wantL = [
            for (var i = 0; i < l.length; i++)
              g * ((i >= 3 ? l[i - 3] : 0) + (i >= 7 ? 0.3 * r[i - 7] : 0)),
          ];
          for (final y in [freq, time]) {
            expect(worstError(y.channels[0], wantL), lessThan(1e-5));
          }
          expect(
            worstError(time.channels[1], freq.channels[1].sublist(0, 24000)),
            lessThan(1e-5),
          );
        },
        timeout: timeout,
      );

      test('an HRIR file gone before the write keeps the old chain', () async {
        final gone = rig.write('gone.wav', wav([dirac(64), dirac(64)]));
        final fl = await ImpulseResponse.load(gone.path);
        final fr = await rig.irOf([silent, dirac(256)], name: 'fr.wav');
        gone.deleteSync();
        final src = rig.write('in.wav', wav([noise(48000), noise(48000)]));
        await openAndWaitForLoad(player, src.path);
        await expectLater(
          player.setAudioEffects([
            HeadphoneEffect(map: front, hrirs: [fl, fr]),
          ]),
          throwsA(isA<ImpulseResponseException>()),
        );
        expect(player.state.settings.audioEffects, isEmpty);
      }, timeout: timeout);

      test('the audio is resampled to the rate of the HRIRs', () async {
        final x = sine(48000, 48000, 997);
        final hrirs = [
          await rig.irOf([dirac(256), silent], rate: 44100, name: 'fl.wav'),
          await rig.irOf([silent, dirac(256)], rate: 44100, name: 'fr.wav'),
        ];
        final y = await rig.render(
          [x, x],
          [HeadphoneEffect(map: front, hrirs: hrirs)],
        );
        expect(y.rate, 44100);
        final level = db(rms(y.channels[0], 4410, 40000) / rms(x));
        expect(level, closeTo(-6, 0.05));
      }, timeout: timeout);
    });
  });
}
