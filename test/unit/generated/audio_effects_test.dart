// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// Unit tests for the effects chain model: `audioEffectsChain` (the `af`
// string an ordered effect list builds) and `audioEffectsDiff` (the live
// `af-command` updates between two lists). Pin the EXACT chain string for
// a few representative filters so a renamed AVOption or an enum mpvValue
// regression is caught at unit-test speed without a real libmpv.
//
// Per-filter wire correctness (every parameter, every default) is covered
// by the generated coverage test; this file checks the model's contract:
// list order is chain order, a filter may repeat and each instance gets
// its own label, disabled stages drop out but keep their label slot, raw
// stages go in verbatim, defaults are NOT emitted, and only same-shape
// parameter changes on command-capable filters update live.

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/generated/audio_effects_settings.dart'
    show audioEffectLabels, audioEffectsChain, audioEffectsDiff;
import 'package:test/test.dart';

void main() {
  group('audioEffectsChain — empty / disabled', () {
    test('empty list → empty string', () {
      expect(audioEffectsChain(const []), '');
    });

    test('every stage disabled → empty string', () {
      expect(audioEffectsChain(const [AcompressorEffect(enabled: false)]), '');
    });

    test('default-valued stage emits the bare filter name', () {
      // No params differ from ffmpeg defaults → `lavfi-acompressor` only.
      expect(
        audioEffectsChain(const [AcompressorEffect()]),
        '@aek_acompressor_0:lavfi-acompressor',
      );
    });
  });

  group('audioEffectsChain — per-filter wire output', () {
    test('acompressor non-default params land in the chain', () {
      final af = audioEffectsChain(const [
        AcompressorEffect(threshold: 0.1, ratio: 6.0),
      ]);
      // Defaults (level_in=1, attack=20, release=250, ...) MUST NOT show up.
      expect(af, startsWith('@aek_acompressor_0:lavfi-acompressor='));
      expect(af, contains('threshold=0.100'));
      expect(af, contains('ratio=6.000'));
      expect(af, isNot(contains('level_in')));
      expect(af, isNot(contains('attack')));
    });

    test('camelCase fields write their ffmpeg option names', () {
      final af = audioEffectsChain(const [
        AcompressorEffect(levelIn: 2.0, levelSc: 0.5),
      ]);
      expect(af, contains('level_in=2.000'));
      expect(af, contains('level_sc=0.500'));
    });

    test('loudnorm targets, through the lowercase option aliases', () {
      // ffmpeg declares I/i, TP/tp, LRA/lra as aliases of one field; the
      // effect exposes the lowercase ones.
      final af = audioEffectsChain(const [
        LoudnormEffect(i: -16.0, tp: -1.0, lra: 11.0),
      ]);
      expect(af, contains('i=-16.000'));
      expect(af, contains('tp=-1.000'));
      expect(af, contains('lra=11.000'));
    });

    test('agate with typed enum + numeric params', () {
      final af = audioEffectsChain(const [
        AgateEffect(
          ratio: 4.0,
          mode: AgateMode.upward,
          link: AgateLink.maximum,
        ),
      ]);
      // Enums emit via `mpvValue` (the exact ffmpeg CONST name).
      expect(af, startsWith('@aek_agate_0:lavfi-agate='));
      expect(af, contains('ratio=4.000'));
      expect(af, contains('mode=upward'));
      expect(af, contains('link=maximum'));
    });

    test('aemphasis: default enum omitted, other values by mpvValue', () {
      expect(
        audioEffectsChain(const [AemphasisEffect()]),
        '@aek_aemphasis_0:lavfi-aemphasis',
      );
      // The Dart member is `n50fm` (digit-prefix escaped); the wire value
      // is the raw ffmpeg name `50fm`.
      expect(
        audioEffectsChain(const [AemphasisEffect(type: AemphasisType.n50fm)]),
        '@aek_aemphasis_0:lavfi-aemphasis=type=50fm',
      );
    });

    test('superequalizer routes digit-prefix bands through `params`', () {
      final af = audioEffectsChain(const [
        SuperequalizerEffect(
          params: {'1b': 1.5, '5b': 0.8, '10b': 1.2, '18b': 0.5},
        ),
      ]);
      expect(af, startsWith('@aek_superequalizer_0:lavfi-superequalizer='));
      expect(af, contains('1b=1.500'));
      expect(af, contains('5b=0.800'));
      expect(af, contains('10b=1.200'));
      expect(af, contains('18b=0.500'));
    });
  });

  group('audioEffectsChain — order and repeated filters', () {
    test('list order is chain order', () {
      final entries = audioEffectsChain(const [
        AtempoEffect(tempo: 0.9),
        AcompressorEffect(),
        LoudnormEffect(),
      ]).split(',');
      expect(entries, [
        '@aek_atempo_0:lavfi-atempo=tempo=0.900',
        '@aek_acompressor_0:lavfi-acompressor',
        '@aek_loudnorm_0:lavfi-loudnorm',
      ]);
    });

    test('a repeated filter gets one label per instance', () {
      final entries = audioEffectsChain(const [
        EqualizerEffect(frequency: 100, gain: 3),
        AcompressorEffect(),
        EqualizerEffect(frequency: 8000, gain: -2),
      ]).split(',');
      expect(entries[0], startsWith('@aek_equalizer_0:lavfi-equalizer='));
      expect(entries[1], '@aek_acompressor_0:lavfi-acompressor');
      expect(entries[2], startsWith('@aek_equalizer_1:lavfi-equalizer='));
    });

    test('a disabled stage drops out but keeps its instance number', () {
      // Toggling the first equalizer must not relabel the second: its
      // af-metadata, taps and live updates all key on the label.
      expect(
        audioEffectsChain(const [
          EqualizerEffect(frequency: 100, gain: 3, enabled: false),
          EqualizerEffect(frequency: 8000, gain: -2),
        ]),
        startsWith('@aek_equalizer_1:'),
      );
      expect(
        audioEffectLabels(const [
          EqualizerEffect(enabled: false),
          EqualizerEffect(),
        ]),
        ['aek_equalizer_0', 'aek_equalizer_1'],
      );
    });
  });

  group('RawAudioEffect', () {
    test('goes in verbatim, unlabelled, where it sits in the list', () {
      expect(
        audioEffectsChain(const [
          RawAudioEffect('lavfi-aresample=48000'),
          AcompressorEffect(threshold: 0.1),
          RawAudioEffect('lavfi-pan=mono|c0=c0+c1'),
        ]),
        'lavfi-aresample=48000,'
        '@aek_acompressor_0:lavfi-acompressor=threshold=0.100,'
        'lavfi-pan=mono|c0=c0+c1',
      );
    });

    test('blank or disabled raw stages are dropped', () {
      expect(
        audioEffectsChain(const [
          RawAudioEffect(''),
          RawAudioEffect('   '),
          RawAudioEffect('lavfi-aecho', enabled: false),
          RawAudioEffect('lavfi-volume=2'),
        ]),
        'lavfi-volume=2',
      );
    });

    test('filterName reads the lavfi filter out of the entry', () {
      expect(const RawAudioEffect('lavfi-aeval=val(0)').filterName, 'aeval');
      expect(const RawAudioEffect('aecho').filterName, 'aecho');
      expect(const RawAudioEffect('lavfi-aecho').filter, isNull);
    });
  });

  group('audioEffectsDiff', () {
    test('identical lists → no commands', () {
      const fx = [EqualizerEffect(gain: 3)];
      expect(audioEffectsDiff(fx, fx), isEmpty);
      expect(audioEffectsDiff(fx, const [EqualizerEffect(gain: 3)]), isEmpty);
    });

    test('a runtime-tunable change updates the right instance live', () {
      final cmds = audioEffectsDiff(
        const [EqualizerEffect(gain: 3), EqualizerEffect(gain: -2)],
        const [EqualizerEffect(gain: 3), EqualizerEffect(gain: -4)],
      );
      expect(cmds, isNotNull);
      expect(cmds, hasLength(1));
      expect(cmds!.single.label, 'aek_equalizer_1');
      expect(cmds.single.option, 'gain');
      expect(cmds.single.filterName, 'equalizer');
    });

    test('shape changes need a rebuild', () {
      const a = [EqualizerEffect(), AcompressorEffect()];
      // Added, removed, reordered, toggled.
      expect(audioEffectsDiff(a, const [...a, AlimiterEffect()]), isNull);
      expect(audioEffectsDiff(a, const [EqualizerEffect()]), isNull);
      expect(
        audioEffectsDiff(a, const [AcompressorEffect(), EqualizerEffect()]),
        isNull,
      );
      expect(
        audioEffectsDiff(a, const [
          EqualizerEffect(enabled: false),
          AcompressorEffect(),
        ]),
        isNull,
      );
    });

    test('a changed raw stage needs a rebuild', () {
      expect(
        audioEffectsDiff(
          const [RawAudioEffect('lavfi-volume=2')],
          const [RawAudioEffect('lavfi-volume=3')],
        ),
        isNull,
      );
    });

    test('a disabled stage can change freely without touching the chain', () {
      expect(
        audioEffectsDiff(
          const [EqualizerEffect(enabled: false, gain: 1)],
          const [EqualizerEffect(enabled: false, gain: 5)],
        ),
        isEmpty,
      );
    });

    // These filters take any runtime option through the generic command
    // handler, which only stores the raw value: what the filter derives
    // from it at setup (alimiter's latency compensation, agate's
    // coefficients and thresholds, the shifters' coefficients) stays as
    // it was, so a live command plays the wrong thing or nothing.
    test('an option the filter reads only at setup needs a rebuild', () {
      const cases = <(String, AudioEffect, AudioEffect)>[
        ('alimiter attack', AlimiterEffect(), AlimiterEffect(attack: 10)),
        ('alimiter latency', AlimiterEffect(), AlimiterEffect(latency: true)),
        ('agate attack', AgateEffect(), AgateEffect(attack: 40)),
        ('agate release', AgateEffect(), AgateEffect(release: 500)),
        ('agate threshold', AgateEffect(), AgateEffect(threshold: 0.5)),
        ('agate knee', AgateEffect(), AgateEffect(knee: 4)),
        (
          'agate detection',
          AgateEffect(),
          AgateEffect(detection: AgateDetection.peak),
        ),
        ('afreqshift order', AfreqshiftEffect(), AfreqshiftEffect(order: 4)),
        ('aphaseshift order', AphaseshiftEffect(), AphaseshiftEffect(order: 4)),
      ];
      for (final (name, from, to) in cases) {
        expect(audioEffectsDiff([from], [to]), isNull, reason: name);
      }
    });

    // From FFmpeg 9.0.3 alimiter derives its release seconds and asc
    // coefficient in filter_frame, at every frame.
    test('the options those filters read per sample still update live', () {
      final cmds = audioEffectsDiff(
        const [AlimiterEffect(), AgateEffect()],
        const [
          AlimiterEffect(limit: 0.5, release: 200, ascLevel: 1),
          AgateEffect(ratio: 4),
        ],
      );
      expect(cmds?.map((c) => '${c.label} ${c.option}'), [
        'aek_alimiter_0 asc_level',
        'aek_alimiter_0 limit',
        'aek_alimiter_0 release',
        'aek_agate_0 ratio',
      ]);
    });

    // af_dynaudnorm.c advances by frame_len * (1 - overlap) samples, at
    // least one: at 1.0 it analyses a whole frame per sample, 14.5 s for
    // 2 s of stereo at 48 kHz. 0.99 keeps it at a hundred frames per
    // frame length, 117 ms for the same 2 s.
    test('dynaudnorm overlap stops short of one sample per frame', () {
      expect(DynaudnormEffect.overlapMax, 0.99);
    });

    // adelay's command sets absolute delays on lines its setup already
    // shortened by the common padding, ignores `all`, does nothing on a
    // filter created without delays, and skips the size check.
    test('an adelay delays change needs a rebuild', () {
      const cases = <(AdelayEffect, AdelayEffect)>[
        (AdelayEffect(delays: '500|500'), AdelayEffect(delays: '600|600')),
        (AdelayEffect(), AdelayEffect(delays: '500')),
        (AdelayEffect(delays: '500'), AdelayEffect()),
        (
          AdelayEffect(all: true, delays: '500'),
          AdelayEffect(all: true, delays: '600'),
        ),
      ];
      for (final (from, to) in cases) {
        expect(
          audioEffectsDiff([from], [to]),
          isNull,
          reason: '${from.delays} to ${to.delays}',
        );
      }
    });
  });

  // F53: compensationdelay's flag macro sits in parentheses, which the
  // parser missed: no option looked runtime, and every change rebuilt.
  test('a compensationdelay change goes live', () {
    final cmds = audioEffectsDiff(
      const [CompensationdelayEffect()],
      const [CompensationdelayEffect(cm: 10)],
    );
    expect(cmds?.map((c) => c.option), ['cm']);
  });

  // F196: `[...]` ends at the `]` that balances the first `[`, so a
  // bracket in a value cut it, and the rest reached the chain.
  group('strings on the wire', () {
    test('a value with a bracket takes the length form', () {
      expect(
        const ArnndnEffect(model: 'x],lavfi-volume=volume=8').toFilterString(),
        'lavfi-arnndn=model=%24%x],lavfi-volume=volume=8',
      );
      // The length counts UTF-8 bytes, as mpv reads them.
      expect(
        const ArnndnEffect(model: '[è').toFilterString(),
        'lavfi-arnndn=model=%3%[è',
      );
    });

    test('a value with no bracket keeps the bracket form', () {
      expect(
        const ArnndnEffect(model: '/m/a:b,c|d.rnnn').toFilterString(),
        'lavfi-arnndn=model=[/m/a:b,c|d.rnnn]',
      );
    });

    test('a params key that is no option name is an ArgumentError', () {
      for (final key in ['0:volume', '1b,lavfi-volume', 'a=b', '']) {
        expect(
          () => SuperequalizerEffect(params: {key: 2}).toFilterString(),
          throwsArgumentError,
          reason: key,
        );
      }
      expect(
        const SuperequalizerEffect(params: {'1b': 2}).toFilterString(),
        'lavfi-superequalizer=1b=2.000',
      );
    });
  });

  group('Enum.fromMpv non-throwing fallback', () {
    test('AemphasisType.fromMpv unknown → first member', () {
      expect(AemphasisType.fromMpv('not_a_real_value'), AemphasisType.col);
      expect(AemphasisType.fromMpv(null), AemphasisType.col);
    });

    test('AemphasisType.fromMpv valid → matching member', () {
      expect(AemphasisType.fromMpv('50fm'), AemphasisType.n50fm);
      expect(AemphasisType.fromMpv('cd'), AemphasisType.cd);
    });

    test('mpvValue round-trips through fromMpv for every member', () {
      for (final v in AemphasisType.values) {
        expect(AemphasisType.fromMpv(v.mpvValue), v);
      }
      for (final v in AfadeCurve.values) {
        expect(AfadeCurve.fromMpv(v.mpvValue), v);
      }
    });
  });

  group('durations on the wire', () {
    // A duration option goes through av_parse_time, which reads digits
    // with a decimal point but no exponent: '5e-4' is refused.
    String startTime(int us) => RegExp(r'start_time=([^:]*)')
        .firstMatch(
          AfadeEffect(startTime: Duration(microseconds: us)).toFilterString(),
        )!
        .group(1)!;

    test('under a millisecond they go out without an exponent', () {
      expect(startTime(500), '0.000500');
      expect(startTime(1), '0.000001');
      expect(startTime(-999), '-0.000999');
      expect(
        audioEffectsDiff(
          const [AfadeEffect()],
          const [AfadeEffect(duration: Duration(microseconds: 500))],
        )!.single.value,
        '0.000500',
      );
    });

    test('every other duration goes out as it did before', () {
      // The format before: 3 decimals when exact, 6 when not, and an
      // exponent under a millisecond.
      String before(double v) {
        final fixed = v.toStringAsFixed(3);
        if (v == 0 || double.parse(fixed) == v) return fixed;
        if (v.abs() < 0.001) return v.toStringAsExponential();
        return v.toStringAsFixed(6);
      }

      final micros = <int>{
        for (var us = -3000; us <= 3000; us++) us,
        for (var us = 3000; us <= 100000000; us += 9973) us,
        for (var us = 1; us < 1 << 62; us *= 3) ...[us, -us],
        999999,
        1000001,
        86400000000,
      }..remove(0);
      var compared = 0;
      for (final us in micros) {
        final old = before(us / 1e6);
        if (old.contains('e')) continue;
        expect(startTime(us), old, reason: '$us us');
        compared++;
      }
      expect(compared, greaterThan(10000));
    });
  });
}
