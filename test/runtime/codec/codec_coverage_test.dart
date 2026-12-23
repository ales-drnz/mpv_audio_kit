// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/codec.dart';
import '../../_helpers/setter_test_helpers.dart';

void main() {
  // The full codec matrix (18 fixtures, ~2 MB) lives in
  // `test/fixtures/codec/`. The same matrix is exercised on iOS /
  // Android by `test_app/integration_test/codec_coverage_test.dart`
  // against the platform's bundled libmpv; this file validates the
  // host (macOS / Linux / Windows) bundled binary.
  final fixturesDir = '${Directory.current.path}/test/fixtures/codec';

  runtimeSuite(() {
    group('Codec coverage — host build', () {
      late Player player;

      setUpAll(() async {
        player = await createTestPlayer();
      });

      tearDownAll(() async {
        await player.stop();
        await player.dispose();
      });

      test(
        'FLAC fixture: at least one codec field carries the family hint',
        () async {
          // The `audio-codec` / `audio-codec-name` split varies across
          // mpv builds — short-vs-descriptive is NOT stable, and either
          // field may be empty on a given file. The wrapper exposes
          // both raw and asks consumers to substring-match against both
          // (see [AudioParams.codec] dartdoc). This test pins the contract.
          final flacPath = '$fixturesDir/flac_44100_16bit.flac';
          if (!File(flacPath).existsSync()) {
            skipMissing('FLAC fixture missing: $flacPath');
            return;
          }
          final result = await verifyCodec(
            player,
            flacPath,
            const CodecExpectation(
              label: 'FLAC contract',
              sampleRate: 44100,
              channels: 2,
              codecHint: 'flac',
            ),
          );
          final c = (result.params.codec ?? '').toLowerCase();
          final cn = (result.params.codecName ?? '').toLowerCase();
          expect(
            c.contains('flac') || cn.contains('flac'),
            isTrue,
            reason:
                'at least one of (codec, codecName) must carry the '
                'flac family hint; got codec="${result.params.codec}", '
                'codecName="${result.params.codecName}"',
          );
        },
        timeout: const Timeout(Duration(seconds: 30)),
      );

      for (final entry in codecMatrix) {
        final filename = entry.$1;
        final expected = entry.$2;
        test(expected.label, () async {
          final path = '$fixturesDir/$filename';
          if (!File(path).existsSync()) {
            skipMissing(
              'Fixture missing: run scripts/generate_codec_fixtures.sh',
            );
            return;
          }
          final result = await verifyCodec(player, path, expected);

          // mpv reports a Windows path with backslashes.
          expect(
            result.path.replaceAll(r'\', '/'),
            path.replaceAll(r'\', '/'),
            reason: 'the player must be on the fixture, not the previous one',
          );
          expect(
            result.params.sampleRate,
            expected.sampleRate,
            reason: 'sample rate must match the fixture for ${expected.label}',
          );
          expect(
            result.params.channelCount,
            expected.channels,
            reason:
                'channel count must match the fixture for ${expected.label}',
          );
          // Zero was seen twice in the CI for the raw TrueHD fixture, whose
          // duration grows with the packets mpv reads, and never on a
          // desktop: whether mpv or the state lacks it is not known.
          final raw = result.duration > Duration.zero
              ? null
              : await player.getRawProperty('duration');
          expect(
            result.duration.inMilliseconds,
            greaterThan(0),
            reason: 'duration must be reported by the demuxer, mpv has $raw',
          );

          // Codec id varies between mpv builds (mp3 vs mp3float, aac vs aac_lc,
          // pcm_s16le vs pcm_s32le, etc.) and the short form lives in either
          // `codec` or `codecName` depending on the mpv version. We accept a
          // case-insensitive substring match against either field — enough to
          // catch a regression where the wrong decoder picked up the file.
          if (expected.codecHint != null) {
            final h = expected.codecHint!.toLowerCase();
            final c = (result.params.codec ?? '').toLowerCase();
            final cn = (result.params.codecName ?? '').toLowerCase();
            expect(
              c.contains(h) || cn.contains(h),
              isTrue,
              reason:
                  'codec id should contain "${expected.codecHint}" for '
                  '${expected.label}; got codec="${result.params.codec}", '
                  'codecName="${result.params.codecName}"',
            );
          }
        }, timeout: const Timeout(Duration(seconds: 30)));
      }
    });
  });
}
