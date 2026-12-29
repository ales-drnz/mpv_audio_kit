// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'dart:math' as math;

import 'package:mpv_audio_kit/src/effects/impulse_response.dart';
import 'package:mpv_audio_kit/src/generated/audio_effects_settings.dart';
import 'package:mpv_audio_kit/src/internals/common/audio_effects_validation.dart';
import 'package:test/test.dart';

ImpulseResponse ir({
  int channels = 1,
  int rate = 48000,
  int frames = 4800,
  String path = '/irs/room.wav',
  int? mask,
}) => ImpulseResponse(
  path: path,
  format: ImpulseResponseFormat.wav,
  sampleRate: rate,
  channels: channels,
  frames: frames,
  channelMask: mask,
);

/// The graph inside the `lavfi=graph=%N%` entry, checked against its length.
String graph(ConvolutionEffect e) {
  final entry = e.toFilterString();
  final m = RegExp(
    r'^lavfi=graph=%(\d+)%(.*)$',
    dotAll: true,
  ).firstMatch(entry);
  expect(m, isNotNull, reason: entry);
  expect(int.parse(m![1]!), m[2]!.length);
  return m[2]!;
}

void main() {
  group('graph', () {
    test('a mono response, wet alone', () {
      expect(
        graph(ConvolutionEffect(ir(rate: 44100))),
        'amovie=filename=file\\\\:/irs/room.wav[ir];'
        '[in]aresample=44100:filter_size=64:phase_shift=12:cutoff=0.98[x];'
        '[x][ir]afir=irnorm=-1:irfmt=mono:minp=1024:maxp=8192:dry=1:wet=1'
        '[out]',
      );
    });

    test('a mix below 1 splits a dry path into amix', () {
      final g = graph(ConvolutionEffect(ir(), gainDb: -6, mix: 0.25));
      expect(g, contains(',asplit[dry][x];[x][ir]afir='));
      expect(g, contains(':wet=0.501187234[wet];'));
      expect(
        g,
        endsWith('[dry][wet]amix=inputs=2:normalize=0:weights=0.75 0.25[out]'),
      );
    });

    test('without a mask, the layout is the WAV order of the count', () {
      for (final (n, layout) in [
        (3, '0x7'),
        (5, '0x37'),
        (6, '0x3f'),
        (7, '0x70f'),
        (8, '0x63f'),
      ]) {
        expect(
          graph(ConvolutionEffect(ir(channels: n))),
          contains(',aformat=channel_layouts=$layout[x];'),
          reason: '$n channels',
        );
      }
    });

    test('a response of several channels sets the layout first', () {
      expect(
        graph(ConvolutionEffect(ir(channels: 2))),
        contains(',aformat=channel_layouts=stereo[x];'),
      );
      expect(
        graph(ConvolutionEffect(ir(channels: 6))),
        contains(',aformat=channel_layouts=0x3f[x];'),
      );
      expect(
        graph(ConvolutionEffect(ir(channels: 2, mask: 0x600))),
        contains(',aformat=channel_layouts=0x600[x];'),
      );
      expect(
        graph(ConvolutionEffect(ir(channels: 6))),
        contains('irfmt=input'),
      );
    });

    test('a true stereo response with a mix pans its wet branch only', () {
      final g = graph(ConvolutionEffect(ir(channels: 4), mix: 0.5));
      expect(
        g,
        contains(
          ',asplit[dry][w];[w]pan=4.0|c0=c0|c1=c0|c2=c1|c3=c1[x];[x][ir]afir=',
        ),
      );
      expect(g, contains(',pan=stereo|c0=c0+c2|c1=c1+c3[wet];[dry][wet]amix='));
    });

    test('a true stereo response crosses through four channels', () {
      final g = graph(ConvolutionEffect(ir(channels: 4)));
      expect(
        g,
        contains(
          ',aformat=channel_layouts=stereo,pan=4.0|c0=c0|c1=c0|c2=c1|c3=c1[x];',
        ),
      );
      expect(g, endsWith(',pan=stereo|c0=c0+c2|c1=c1+c3[out]'));
    });

    test('a response past 30 s raises maxir', () {
      expect(
        graph(ConvolutionEffect(ir(frames: 48000 * 30))),
        isNot(contains('maxir')),
      );
      expect(
        graph(ConvolutionEffect(ir(frames: 48000 * 30 + 1))),
        contains(':maxir=31'),
      );
    });

    test('the lowest gain mutes the convolved signal', () {
      expect(
        graph(ConvolutionEffect(ir(), gainDb: ConvolutionEffect.minGainDb)),
        contains(':wet=0[out]'),
      );
    });

    test('a backslash stays in the path, and a space at either end too', () {
      // A backslash names a file on Linux, macOS and Android; Windows
      // takes it as a separator, escaped all the same.
      expect(
        graph(ConvolutionEffect(ir(path: r'/irs/a\b.wav'))),
        startsWith(r'amovie=filename=file\\:/irs/a\\\\b.wav[ir];'),
      );
      expect(
        graph(ConvolutionEffect(ir(path: '/irs/ room.wav '))),
        startsWith(r'amovie=filename=file\\:/irs/\\\ room.wav\\\ [ir];'),
      );
    });

    test('a hostile path is escaped twice, for the option and the graph', () {
      final g = graph(ConvolutionEffect(ir(path: r"/a b'c:d[e],f;g\h.wav")));
      // Option level: \ ' : and spaces get a backslash; graph level:
      // \ ' [ ] , ; and spaces get one more, the backslashes of the
      // first level included.
      expect(
        g,
        startsWith(
          r"amovie=filename=file\\:/a\\\ b\\\'c\\:d\[e\]\,f\;g\\\\h.wav[ir];",
        ),
      );
    });
  });

  group('live changes', () {
    test('gainDb and mix go to afir and amix under the stage label', () {
      final a = ConvolutionEffect(ir(), mix: 0.5);
      final b = a.copyWith(gainDb: -3, mix: 0.7);
      expect(audioEffectsDiff([a], [b]), [
        (
          label: 'aek_convolution_0',
          option: 'wet',
          value: '0.707945784',
          filterName: 'afir',
        ),
        (
          label: 'aek_convolution_0',
          option: 'weights',
          value: '0.3 0.7',
          filterName: 'amix',
        ),
      ]);
    });

    test('a mix crossing 1 or another response rebuilds', () {
      final a = ConvolutionEffect(ir(), mix: 0.5);
      expect(audioEffectsDiff([a], [a.copyWith(mix: 1)]), isNull);
      expect(audioEffectsDiff([a], [a.copyWith(ir: ir(rate: 44100))]), isNull);
      expect(audioEffectsDiff([a], [a]), isEmpty);
    });

    test('the gain alone changes live at a mix of 1', () {
      final a = ConvolutionEffect(ir());
      expect(audioEffectsDiff([a], [a.copyWith(gainDb: 6)]), [
        (
          label: 'aek_convolution_0',
          option: 'wet',
          value: '1.995262315',
          filterName: 'afir',
        ),
      ]);
    });
  });

  group('values', () {
    test('a stage is a convolution with no typed filter', () {
      final e = ConvolutionEffect(ir());
      expect((e.filterName, e.filter), ('convolution', null));
    });

    test('equal stages are equal, hash alike, and copy with changes', () {
      final a = ConvolutionEffect(ir(), gainDb: -3, mix: 0.5);
      final b = ConvolutionEffect(ir(), gainDb: -3, mix: 0.5);
      expect(b, a);
      expect(b.hashCode, a.hashCode);
      expect(a.copyWith(), a);
      expect(a.copyWith(enabled: false), isNot(a));
      expect(a.copyWith(gainDb: -4), isNot(a));
      expect(a.copyWith(mix: 0.6), isNot(a));
      expect(a.copyWith(ir: ir(path: '/irs/hall.wav')), isNot(a));
      expect(
        '$a',
        allOf(
          startsWith('ConvolutionEffect('),
          contains('gainDb: -3.0'),
          contains('mix: 0.5'),
          contains('/irs/room.wav'),
        ),
      );
    });
  });

  group('ramps', () {
    List<List<String>> steps(List<AudioEffect> a, List<AudioEffect> b) => [
      for (final step in audioEffectsRamp(a, b))
        [
          for (final c in step)
            '${c.label} ${c.filterName} ${c.option} ${c.value}',
        ],
    ];

    test('a gain change ramps in amplitude, four steps before the target', () {
      final a = ConvolutionEffect(ir(), mix: 0.5);
      // From 1 to 0.5 in amplitude (-6.0206 dB).
      final b = a.copyWith(gainDb: 20 * math.log(0.5) / math.ln10);
      expect(steps([a], [b]), [
        ['aek_convolution_0 afir wet 0.9'],
        ['aek_convolution_0 afir wet 0.8'],
        ['aek_convolution_0 afir wet 0.7'],
        ['aek_convolution_0 afir wet 0.6'],
      ]);
      expect(audioEffectsDiff([a], [b])!.single.value, '0.5');
    });

    test('a mix change ramps the weights, and both ramp together', () {
      final a = ConvolutionEffect(ir(), mix: 0);
      expect(steps([a], [a.copyWith(mix: 0.5)]), [
        ['aek_convolution_0 amix weights 0.9 0.1'],
        ['aek_convolution_0 amix weights 0.8 0.2'],
        ['aek_convolution_0 amix weights 0.7 0.3'],
        ['aek_convolution_0 amix weights 0.6 0.4'],
      ]);
      final both = steps([a], [a.copyWith(mix: 0.5, gainDb: -60)]);
      expect(both, hasLength(ConvolutionEffect.rampSteps - 1));
      expect(both.first, [
        'aek_convolution_0 afir wet 0.8',
        'aek_convolution_0 amix weights 0.9 0.1',
      ]);
    });

    test('no ramp without a live change, nor for another stage', () {
      final a = ConvolutionEffect(ir(), mix: 0.5);
      expect(steps([a], [a]), isEmpty);
      expect(steps([a], [a.copyWith(ir: ir(rate: 44100))]), isEmpty);
      expect(steps([a], [a.copyWith(enabled: false)]), isEmpty);
      const eq = EqualizerEffect(frequency: 1000);
      expect(
        steps([eq, a], [eq.copyWith(gain: 6), a.copyWith(mix: 0.6)]),
        everyElement(
          everyElement(startsWith('aek_convolution_0 amix weights ')),
        ),
      );
    });
  });

  group('validation', () {
    test('a response described by hand is checked as a loaded one', () {
      for (final bad in [
        ir(rate: 0),
        ir(frames: 0),
        ir(channels: 0),
        ir(channels: 9),
        ir(rate: 1000, frames: 61000),
        ir(channels: 2, mask: 0x7),
      ]) {
        expect(
          () => validateAudioEffects([ConvolutionEffect(bad)]),
          throwsArgumentError,
          reason: '$bad',
        );
      }
    });

    test('a gain or a mix out of range is refused before the chain', () {
      for (final e in [
        ConvolutionEffect(ir(), gainDb: 20.5),
        ConvolutionEffect(ir(), gainDb: -61),
        ConvolutionEffect(ir(), gainDb: double.nan),
        ConvolutionEffect(ir(), mix: -0.1),
        ConvolutionEffect(ir(), mix: 1.1),
        ConvolutionEffect(ir(), mix: double.nan),
      ]) {
        expect(() => validateAudioEffects([e]), throwsRangeError, reason: '$e');
      }
    });

    test('the bounds themselves pass, and a disabled stage is not checked', () {
      validateAudioEffects([
        ConvolutionEffect(ir(), gainDb: 20, mix: 0),
        ConvolutionEffect(ir(), gainDb: -60),
        ConvolutionEffect(ir(), gainDb: 99, enabled: false),
      ]);
    });
  });
}
