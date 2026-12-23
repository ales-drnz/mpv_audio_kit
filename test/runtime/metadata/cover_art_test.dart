// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

void main() {
  // Cover-art stream contract — verifies the public typed surface
  // for embedded artwork. The runtime tests in `runtime/` already assert
  // the underlying mpv property `embedded-cover-art-mime`; this file
  // covers the **stream** wiring on top of that property:
  //   - file with attached cover  → emit a CoverArt with non-empty
  //     bytes and the right mime
  //   - file without artwork      → emit `null` so consumers can clear
  //     stale UI on track change
  //
  // The two emissions are observed in succession on the same Player.
  final fixturesDir = '${Directory.current.path}/test/fixtures';

  runtimeSuite(() {
    test('coverArt stream emits bytes for cover, null for non-cover', () async {
      final player = await buildPlayer();

      try {
        // Subscribed before open: the embedded cover rides the FILE_LOADED
        // payload, and the replay only gives a late subscriber the current
        // cover, not one a later file already replaced.
        final coverFuture = player.stream.coverArt
            .firstWhere((c) => c != null && c.bytes.isNotEmpty)
            .timeout(const Duration(seconds: 10));

        final coverPath = '$fixturesDir/sine_with_cover.flac';
        if (!File(coverPath).existsSync()) {
          skipMissing('Cover fixture missing: $coverPath');
          return;
        }
        await player.open(Media(coverPath), play: false);

        final cover = await coverFuture;
        expect(cover, isNotNull);
        expect(
          cover!.bytes.isNotEmpty,
          isTrue,
          reason: 'fixture has a 64×64 PNG attached_pic; bytes must arrive',
        );
        expect(
          cover.mimeType,
          'image/png',
          reason: 'fixture is muxed with a PNG cover',
        );

        // README contract: state.coverArt mirrors the latest stream emit
        // synchronously. Pin it.
        expect(
          player.state.file.coverArt,
          isNotNull,
          reason: 'state.coverArt must mirror the latest stream emit',
        );
        expect(player.state.file.coverArt!.bytes, equals(cover.bytes));
        expect(player.state.file.coverArt!.mimeType, equals(cover.mimeType));

        // Now load a fixture WITHOUT attached art. The stream contract says
        // we should observe a `null` emit so consumers can clear the
        // previous track's artwork.
        final clearedFuture = player.stream.coverArt
            .firstWhere((c) => c == null)
            .timeout(const Duration(seconds: 10));

        final plainPath = '$fixturesDir/sine_440hz_1s.wav';
        if (!File(plainPath).existsSync()) {
          skipMissing('Plain fixture missing: $plainPath');
          return;
        }
        await player.open(Media(plainPath), play: false);

        final cleared = await clearedFuture;
        expect(
          cleared,
          isNull,
          reason:
              'opening a file without attached art must emit `null` so '
              'UIs can clear stale artwork on track change',
        );
        expect(
          player.state.file.coverArt,
          isNull,
          reason: 'state.coverArt must mirror the cleared stream emit',
        );
      } finally {
        await player.stop();
        await player.dispose();
      }
    }, timeout: const Timeout(Duration(seconds: 30)));

    // Leaving no file loaded, however it happens, clears what belonged to
    // the last one; mpv keeps its analysis, so nothing may poll it back.
    for (final (name, unload) in <(String, Future<void> Function(Player))>[
      ('stop()', (p) => p.stop()),
      ('clearPlaylist()', (p) => p.clearPlaylist()),
    ]) {
      test('$name clears the cover, waveform and loudness scan', () async {
        final coverPath = '$fixturesDir/sine_with_cover.flac';
        if (!File(coverPath).existsSync()) {
          skipMissing('Cover fixture missing: $coverPath');
          return;
        }
        final player = await buildPlayer();
        WaveformData? wave;
        LoudnessScan? scan;
        final subs = [
          player.stream.waveform.listen((w) => wave = w),
          player.stream.loudnessScan.listen((l) => scan = l),
        ];
        try {
          await player.open(Media(coverPath), play: false);
          await waitUntil(
            () =>
                player.state.file.coverArt != null &&
                wave != null &&
                !wave!.decoding &&
                scan != null,
            reason: 'cover, settled waveform and scan of the loaded file',
          );

          await unload(player);
          await waitUntil(
            () =>
                player.state.file.path.isEmpty &&
                player.state.file.coverArt == null,
            reason: () => 'mpv idle with no file after $name',
          );
          // Longer than the pipelines' poll interval.
          await Future<void>.delayed(const Duration(milliseconds: 500));
          expect(await player.stream.coverArt.first, isNull);
          expect(wave, isNull);
          expect(scan, isNull);
        } finally {
          for (final sub in subs) {
            await sub.cancel();
          }
          await player.dispose();
        }
      }, timeout: const Timeout(Duration(seconds: 30)));
    }
  });
}
