// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:mpv_audio_kit/src/effects/impulse_response.dart';
import 'package:mpv_audio_kit/src/generated/audio_effects_settings.dart';
import 'package:mpv_audio_kit/src/internals/common/audio_effects_validation.dart';
import 'package:test/test.dart';

ImpulseResponse hrir(String name, {int channels = 2, int rate = 48000}) =>
    ImpulseResponse(
      path: '/hrir/$name.wav',
      format: ImpulseResponseFormat.wav,
      sampleRate: rate,
      channels: channels,
      frames: 256,
    );

const front = [HeadphoneSpeaker.frontLeft, HeadphoneSpeaker.frontRight];

const surround = [
  HeadphoneSpeaker.frontLeft,
  HeadphoneSpeaker.frontRight,
  HeadphoneSpeaker.frontCenter,
  HeadphoneSpeaker.lowFrequency,
  HeadphoneSpeaker.backLeft,
  HeadphoneSpeaker.backRight,
];

String graph(HeadphoneEffect e) {
  final m = RegExp(
    r'^lavfi=graph=%(\d+)%(.*)$',
    dotAll: true,
  ).firstMatch(e.toFilterString());
  expect(m, isNotNull);
  expect(int.parse(m![1]!), m[2]!.length);
  return m[2]!;
}

void main() {
  group('graph', () {
    test('one stereo HRIR per speaker, in the order of the map', () {
      expect(
        graph(HeadphoneEffect(map: front, hrirs: [hrir('fl'), hrir('fr')])),
        r'amovie=filename=file\\:/hrir/fl.wav[h0];'
        r'amovie=filename=file\\:/hrir/fr.wav[h1];'
        '[in]aresample=48000:filter_size=64:phase_shift=12:cutoff=0.98'
        ',aformat=channel_layouts=FL+FR[x];'
        '[x][h0][h1]headphone=map=FL|FR:hrir=stereo:gain=0:lfe=0:type=freq'
        '[out]',
      );
    });

    test('one multichannel HRIR for 5.1, at its own rate', () {
      final g = graph(
        HeadphoneEffect(
          map: surround,
          hrirs: [hrir('all', channels: 12, rate: 44100)],
          format: HeadphoneHrirFormat.multichannel,
          gainDb: -3.5,
          lfeGainDb: 6,
          processing: HeadphoneProcessing.time,
        ),
      );
      expect(g, contains('[in]aresample=44100:'));
      expect(g, contains(',aformat=channel_layouts=FL+FR+FC+LFE+BL+BR[x];'));
      expect(
        g,
        endsWith(
          '[x][h0]headphone=map=FL|FR|FC|LFE|BL|BR:hrir=multich'
          ':gain=-3.5:lfe=6:type=time[out]',
        ),
      );
    });

    test('nothing changes live: a change rebuilds', () {
      final a = HeadphoneEffect(map: front, hrirs: [hrir('fl'), hrir('fr')]);
      expect(audioEffectsDiff([a], [a.copyWith(gainDb: -1)]), isNull);
      expect(
        audioEffectsDiff(
          [a],
          [
            HeadphoneEffect(map: front, hrirs: [hrir('fl'), hrir('fr')]),
          ],
        ),
        isEmpty,
      );
    });
  });

  group('values', () {
    final a = HeadphoneEffect(map: front, hrirs: [hrir('fl'), hrir('fr')]);

    test('a stage is a headphone with no typed filter', () {
      expect((a.filterName, a.filter), ('headphone', null));
    });

    test('equal stages are equal and hash alike, lists by their items', () {
      final b = HeadphoneEffect(
        map: List.of(front),
        hrirs: [hrir('fl'), hrir('fr')],
      );
      expect(b, a);
      expect(b.hashCode, a.hashCode);
      expect(
        HeadphoneEffect(map: front.reversed.toList(), hrirs: a.hrirs),
        isNot(a),
      );
      expect(HeadphoneEffect(map: front, hrirs: [hrir('fl')]), isNot(a));
    });

    test('copyWith replaces what it is given and keeps the rest', () {
      expect(a.copyWith(), a);
      final c = a.copyWith(
        format: HeadphoneHrirFormat.multichannel,
        hrirs: [hrir('both', channels: 4)],
        gainDb: -2,
        lfeGainDb: 3,
        processing: HeadphoneProcessing.time,
        enabled: false,
      );
      expect(
        (c.map, c.format, c.gainDb, c.lfeGainDb, c.processing, c.enabled),
        (
          front,
          HeadphoneHrirFormat.multichannel,
          -2.0,
          3.0,
          HeadphoneProcessing.time,
          false,
        ),
      );
      expect(c.hrirs.single.path, '/hrir/both.wav');
      expect(a.copyWith(map: surround).map, surround);
      expect(
        '$c',
        allOf(
          startsWith('HeadphoneEffect('),
          contains('HeadphoneHrirFormat.multichannel'),
          contains('lfeGainDb: 3.0'),
        ),
      );
    });
  });

  group('validation', () {
    test('a valid stage passes', () {
      validateAudioEffects([
        HeadphoneEffect(map: front, hrirs: [hrir('fl'), hrir('fr')]),
        HeadphoneEffect(
          map: front,
          hrirs: [hrir('both', channels: 4)],
          format: HeadphoneHrirFormat.multichannel,
          gainDb: -20,
          lfeGainDb: 40,
        ),
      ]);
    });

    test('gains out of range are refused', () {
      for (final e in [
        HeadphoneEffect(map: front, hrirs: [hrir('a'), hrir('b')], gainDb: 41),
        HeadphoneEffect(
          map: front,
          hrirs: [hrir('a'), hrir('b')],
          lfeGainDb: -21,
        ),
        HeadphoneEffect(
          map: front,
          hrirs: [hrir('a'), hrir('b')],
          gainDb: double.nan,
        ),
      ]) {
        expect(() => validateAudioEffects([e]), throwsRangeError);
      }
    });

    test('a map and HRIRs that do not fit are refused', () {
      for (final e in [
        const HeadphoneEffect(map: [], hrirs: []),
        HeadphoneEffect(
          map: const [HeadphoneSpeaker.frontLeft, HeadphoneSpeaker.frontLeft],
          hrirs: [hrir('a'), hrir('b')],
        ),
        HeadphoneEffect(map: front, hrirs: [hrir('a')]),
        HeadphoneEffect(map: front, hrirs: [hrir('a'), hrir('b', channels: 1)]),
        HeadphoneEffect(map: front, hrirs: [hrir('a'), hrir('b', rate: 44100)]),
        HeadphoneEffect(
          map: front,
          hrirs: [hrir('all')],
          format: HeadphoneHrirFormat.multichannel,
        ),
      ]) {
        expect(
          () => validateAudioEffects([e]),
          throwsArgumentError,
          reason: '$e',
        );
      }
    });

    test('an HRIR longer than headphone takes is refused', () {
      ImpulseResponse long(String name, {int channels = 2}) => ImpulseResponse(
        path: '/hrir/$name.wav',
        format: ImpulseResponseFormat.wav,
        sampleRate: 48000,
        channels: channels,
        frames: HeadphoneEffect.maxHrirFrames + 1,
      );
      expect(
        () => validateAudioEffects([
          HeadphoneEffect(map: front, hrirs: [hrir('fl'), long('fr')]),
        ]),
        throwsArgumentError,
      );
      expect(
        () => validateAudioEffects([
          HeadphoneEffect(
            map: front,
            hrirs: [long('both', channels: 4)],
            format: HeadphoneHrirFormat.multichannel,
          ),
        ]),
        throwsArgumentError,
      );
    });

    test('a response described by hand is checked as a loaded one', () {
      for (final bad in [
        const ImpulseResponse(
          path: '/hrir/a.wav',
          format: ImpulseResponseFormat.wav,
          sampleRate: 0,
          channels: 2,
          frames: 256,
        ),
        const ImpulseResponse(
          path: '/hrir/a.wav',
          format: ImpulseResponseFormat.wav,
          sampleRate: 48000,
          channels: 2,
          frames: 0,
        ),
      ]) {
        expect(
          () => validateAudioEffects([
            HeadphoneEffect(map: front, hrirs: [bad, bad]),
          ]),
          throwsArgumentError,
          reason: '$bad',
        );
      }
    });

    test('a multichannel set of 9 speakers passes', () {
      const all = HeadphoneSpeaker.values;
      validateAudioEffects([
        HeadphoneEffect(
          map: all,
          hrirs: [hrir('all', channels: 2 * all.length)],
          format: HeadphoneHrirFormat.multichannel,
        ),
      ]);
    });

    test('a disabled stage is not checked', () {
      validateAudioEffects([
        const HeadphoneEffect(map: [], hrirs: [], enabled: false),
      ]);
    });
  });
}
