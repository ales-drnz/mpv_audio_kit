// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// Schema-vs-reality runtime gate. The companion to the generated
// `audio_effects_runtime_coverage_test.dart`: instead of loading each
// filter at its defaults, this test feeds each typed effect
// corner-case (min / max for every numeric param) to a live mpv
// instance via `setAudioEffects` and captures any AVOption-rejection
// errors. A corner whose value is the default sends the bare filter,
// which that test opens already: it is left out.
//
// What this catches that the other test misses:
//   * Codegen parser bugs that make `*Min` / `*Max` constants land
//     outside ffmpeg's actual AVOption range (the canonical regression:
//     `drmeter.length` got `min=10, max=None` for months because the
//     parser misread `.01` as a designated initialiser).
//   * Schema↔ffmpeg version drift on a binary bump.
//
// The corner manifest is auto-generated alongside the coverage test
// (see `_audio_effects_param_corners.dart`); this file is a thin
// hand-written iterator with the runtime plumbing.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/filter_sets.dart';
import '../../_helpers/mpv_error_capture.dart';
import '../../_helpers/setter_test_helpers.dart';
import '../../generated/_audio_effects_param_corners.dart';

void main() {
  // Stereo at 48 kHz, which every filter takes, looped and playing: each
  // new chain gets audio, so each filter is really configured. A short
  // paused file stops feeding the chain once its end has gone through.
  final fixturePath =
      '${Directory.current.path}/test/fixtures/sine_stereo_48k_5s.flac';

  // Specific (filter, label) corners that ffmpeg rejects because of
  // CROSS-PARAM constraints the codegen cannot know about. Each one is
  // a relation between two AVOptions on the same filter — setting the
  // tested param to its corner value violates the relation against
  // the other param's default. Not codegen bugs.
  const skipCorners = <String>{
    // surround: ffmpeg requires `lfe_low < lfe_high`. Default
    // lfe_low=128, lfe_high=256.
    //   * `lfe_high=lfeHighMin (0)` < default lfe_low (128) → reject
    //   * `lfe_low=lfeLowMax (256)` >= default lfe_high (256) → reject
    'surround.lfe_high=lfeHighMin',
    'surround.lfe_low=lfeLowMax',
    // afade: AVOption declares `start_sample` max as I64_MAX,
    // but the filter rejects it at init time — `start_sample +
    // nb_samples` would overflow internally. Min is
    // accepted; only the I64_MAX extreme blows up.
    'afade.start_sample=startSampleMax',
    // firequalizer: AVOption declares `delay` up to 1e10 s, but a kernel
    // that long overflows to nan or infinity on macOS ("filter kernel
    // contains nan or infinity"). Min is accepted.
    'firequalizer.delay=delayMax',
  };

  late Player player;

  runtimeSuite(fixturePath: fixturePath, () {
    setUpAll(() async {
      player = await buildPlayer(
        configuration: const PlayerConfiguration(logLevel: LogLevel.error),
      );
      await player.setLoop(Loop.file);
      await player.open(Media(fixturePath), play: true);
      await player.stream.seekCompleted.first.timeout(
        const Duration(seconds: 10),
      );
    });

    tearDownAll(() async {
      await player.dispose();
    });

    // One test per filter, on the same player: a rejection is reported
    // under its filter, and a native crash stops in the test of the filter
    // that caused it, whose name the runner prints before it starts.
    final byFilter = <String, List<ChainCase>>{};
    var bare = 0;
    for (final corner in kFilterParamCorners) {
      if (kFiltersNeedingParams.contains(corner.filter) ||
          skipCorners.contains('${corner.filter}.${corner.label}')) {
        continue;
      }
      if (corner.bundle.single.toFilterString() == 'lavfi-${corner.filter}') {
        bare++;
        continue;
      }
      (byFilter[corner.filter] ??= []).add((
        key: '${corner.filter}.${corner.label}',
        bundle: corner.bundle,
      ));
    }

    test('the manifest has corners to check', () {
      expect(byFilter, isNotEmpty);
      // Most corners are not the default: more left out than this means
      // that toFilterString drops values it should send.
      expect(bare, lessThan(kFilterParamCorners.length ~/ 4));
    });

    for (final MapEntry(key: filter, value: cases) in byFilter.entries) {
      test('$filter accepts the codegen Min and Max of every numeric param '
          'in mpv', () async {
        final failures = {
          for (final MapEntry(:key, :value) in (await captureChainErrorsEach(
            player,
            cases,
          )).entries)
            key: value.map((e) => e.text.trim()).toList(),
        };
        if (failures.isEmpty) return;
        final buf = StringBuffer()
          ..writeln(
            '${failures.length} of ${cases.length} corners of $filter '
            'produced mpv errors:',
          );
        for (final key in failures.keys.toList()..sort()) {
          buf.writeln('  - $key:');
          for (final msg in failures[key]!) {
            buf.writeln('      $msg');
          }
        }
        fail(buf.toString());
      });
    }

    test('durations under a millisecond reach mpv', () async {
      // av_parse_time refuses an exponent, which these once carried.
      const us500 = Duration(microseconds: 500);
      final errors = await captureChainErrors(player, const [
        AfadeEffect(startTime: us500, duration: us500),
        SilenceremoveEffect(window: us500, startDuration: us500),
        ApadEffect(padDur: us500),
      ]);
      await player.setAudioEffects(const []);
      expect(errors.map((e) => e.text.trim()), isEmpty);
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
