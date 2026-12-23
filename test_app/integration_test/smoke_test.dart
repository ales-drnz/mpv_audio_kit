// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// On-device smoke test for mpv_audio_kit.
//
// Scope: verify that the libmpv the package's build hook bundles loads on
// the device (libmpv_audio_kit.so on Android, libmpv_audio_kit.framework on
// iOS and macOS) and that an end-to-end open / play / observe / dispose
// cycle succeeds. The 246 host tests in `test/` already
// cover Dart-side logic exhaustively — this suite intentionally stays
// shallow and focuses only on what changes between platforms.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '_helpers/asset_fixture.dart';

/// A stereo response of 256 decaying samples as a 48 kHz float WAV.
Uint8List _hrirWav(int seed) {
  const frames = 256;
  final r = math.Random(seed);
  final b = ByteData(44 + frames * 8);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, 36 + frames * 8, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 3, Endian.little)
    ..setUint16(22, 2, Endian.little)
    ..setUint32(24, 48000, Endian.little)
    ..setUint32(28, 48000 * 8, Endian.little)
    ..setUint16(32, 8, Endian.little)
    ..setUint16(34, 32, Endian.little);
  tag(36, 'data');
  b.setUint32(40, frames * 8, Endian.little);
  for (var i = 0; i < frames * 2; i++) {
    final v = (r.nextDouble() - 0.5) * math.exp(-i / 80);
    b.setFloat32(44 + i * 4, v, Endian.little);
  }
  return b.buffer.asUint8List();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // libmpv is the code asset the build hook bundles, bound with @Native.
  // No explicit path argument: that's the whole point of the check.
  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  group('mpv_audio_kit on-device smoke', () {
    late Player player;
    late String shortFixture;

    Directory? responses;

    setUp(() async {
      shortFixture = await materializeFixture('sine_440hz_1s.wav');
      player = Player(
        configuration: const PlayerConfiguration(logLevel: LogLevel.off),
      );
      // Force the null audio output so the test harness never holds a real
      // audio device — important on simulators that don't expose one and on
      // CI machines where audio focus would be flaky.
      await player.setRawProperty('ao', 'null');
    });

    tearDown(() async {
      await player.stop();
      await player.dispose();
      // Only now: the filter holds its files open, and Windows deletes none
      // that is.
      await responses?.delete(recursive: true);
      responses = null;
    });

    testWidgets('libmpv loads and a Player can be constructed', (_) async {
      // A reply from mpv means the bundled library loaded, its symbols
      // resolved and the core started. The version carries the release
      // the package pins.
      final version = await player.getRawProperty('mpv-version');
      expect(version, isNotNull);
      expect(version, contains('+r'));
    });

    testWidgets('open() on a bundled fixture settles duration', (_) async {
      await player.open(Media(shortFixture), play: false);
      final d = await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 0)
          .timeout(const Duration(seconds: 10));
      expect(d.inMilliseconds, greaterThan(0));
    });

    testWidgets('play / pause flips state via the core-idle observer', (
      _,
    ) async {
      await player.open(Media(shortFixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 0)
          .timeout(const Duration(seconds: 10));

      await player.play();
      await player.stream.playing
          .firstWhere((p) => p)
          .timeout(const Duration(seconds: 5));
      expect(player.state.playback.playing, isTrue);

      await player.pause();
      await player.stream.playing
          .firstWhere((p) => !p)
          .timeout(const Duration(seconds: 5));
      expect(player.state.playback.playing, isFalse);
    });

    testWidgets('seek absolute moves position', (_) async {
      // Use the 3-second chapters fixture — long enough that a 500 ms seek
      // doesn't race the EOF on a 1-second sine wave.
      final longFixture = await materializeFixture('with_chapters.mka');
      await player.open(Media(longFixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 2500)
          .timeout(const Duration(seconds: 10));

      final waitFor400 = player.stream.position
          .firstWhere((p) => p.inMilliseconds >= 400)
          .timeout(const Duration(seconds: 5));
      await player.seek(const Duration(milliseconds: 500));
      await waitFor400;
      expect(player.state.playback.position.inMilliseconds, greaterThan(400));
    });

    testWidgets('audio-params observer reports the fixture sample rate', (
      _,
    ) async {
      // 88.2 kHz is unusual enough that a buggy NODE_MAP int64 parser would
      // produce a different number — the assertion catches a regression in
      // the FFI bridge, not just "any value is fine".
      final exoticFixture = await materializeFixture('sine_88200hz.flac');
      await player.open(Media(exoticFixture), play: false);
      final params = await player.stream.audioParams
          .firstWhere((p) => p.sampleRate == 88200)
          .timeout(const Duration(seconds: 10));
      expect(params.sampleRate, 88200);
    });

    testWidgets('embedded cover art mime is exposed by the FFI bridge', (
      _,
    ) async {
      // Cover art relies on the `embedded-cover-art-mime` property, which
      // the patched libmpv exposes on every platform.
      final coverFixture = await materializeFixture('sine_with_cover.flac');
      final restartCompleter = Completer<void>();
      final sub = player.stream.seekCompleted.listen((_) {
        if (!restartCompleter.isCompleted) restartCompleter.complete();
      });
      try {
        await player.open(Media(coverFixture), play: false);
        await restartCompleter.future.timeout(const Duration(seconds: 10));
      } finally {
        await sub.cancel();
      }
      final mime = await player.getRawProperty('embedded-cover-art-mime');
      expect(
        mime,
        'image/png',
        reason:
            'fixture is muxed with a PNG cover; an empty/wrong mime '
            'would mean the FFI bridge for cover art is broken on this '
            'platform',
      );
    });

    testWidgets('typed setter (setVolume) round-trips through the platform '
        'binary', (_) async {
      // The host suite already covers setVolume exhaustively against the
      // patched desktop build. On iOS / Android the libmpv binary is
      // separately compiled and downloaded from GitHub Releases; if its
      // FFI symbol table or property dispatch differs in any way, a
      // typed setter is the cheapest way to catch the regression. Volume
      // is a good probe because it has an optimistic state update + a
      // property observer round-trip — exercising both directions of the
      // bridge at once.
      // The stream replays the current value (100), so only the set can
      // satisfy the wait.
      final waitFor = player.stream.volume
          .firstWhere((v) => v == 73.0)
          .timeout(const Duration(seconds: 5));
      await player.setVolume(73.0);
      expect(
        player.state.settings.volume,
        73.0,
        reason:
            'optimistic state update should reflect the requested '
            'value synchronously, regardless of platform binary',
      );
      await waitFor;
      expect(player.state.settings.volume, 73.0);
    });

    testWidgets('an impulse response loads from an asset and plays', (_) async {
      // The asset is copied to a temporary file, whose path amovie opens
      // inside the graph: a path this system writes that the chain must
      // reach (a sandbox, spaces).
      final ir = await ImpulseResponse.load(
        'asset://assets/fixtures/ir_dirac_48k.wav',
      );
      expect((ir.sampleRate, ir.channels, ir.frames), (48000, 1, 256));
      expect(ir.analysis?.latencySamples, 0);
      await player.open(Media(shortFixture), play: false);
      await player.stream.duration
          .firstWhere((d) => d.inMilliseconds > 0)
          .timeout(const Duration(seconds: 10));
      // A file the graph cannot open makes the write throw.
      await player.setAudioEffects([ConvolutionEffect(ir, gainDb: -6)]);
      final played = player.stream.position
          .firstWhere((p) => p.inMilliseconds >= 300)
          .timeout(const Duration(seconds: 10));
      await player.play();
      await played;
      expect(player.state.settings.audioEffects, hasLength(1));

      // A seek rebuilds the graph, which opens the file again.
      final landed = player.stream.seekCompleted.first.timeout(
        const Duration(seconds: 10),
      );
      await player.setLoop(Loop.file);
      await player.seek(const Duration(milliseconds: 100));
      await landed;
      await player.stream.position
          .firstWhere((p) => p.inMilliseconds >= 300)
          .timeout(const Duration(seconds: 10));
    });

    testWidgets('a headphone stage plays with responses from files', (_) async {
      final dir = await Directory.systemTemp.createTemp('mak_hrir');
      responses = dir;
      Future<ImpulseResponse> hrir(int seed) async {
        final f = File('${dir.path}/h$seed.wav');
        await f.writeAsBytes(_hrirWav(seed), flush: true);
        return ImpulseResponse.load(f.path);
      }

      await player.setAudioEffects([
        HeadphoneEffect(
          map: const [HeadphoneSpeaker.frontLeft, HeadphoneSpeaker.frontRight],
          hrirs: [await hrir(1), await hrir(2)],
        ),
      ]);
      final played = player.stream.position
          .firstWhere((p) => p.inMilliseconds >= 300)
          .timeout(const Duration(seconds: 10));
      await player.setLoop(Loop.file);
      await player.open(Media(shortFixture), play: true);
      await played;
    });

    testWidgets('the spectrum emits frames while playing', (_) async {
      await player.setLoop(Loop.file);
      final frame = player.stream.fft.first.timeout(
        const Duration(seconds: 10),
      );
      await player.open(Media(shortFixture), play: true);
      await frame;
    });
  });
}
