// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The three outputs of Android on a real audio server: audiotrack, which
// the player uses, and aaudio and opensles, which an app can choose with
// setAudioDriver. Each one plays at the speed of the clock, holds the
// position while paused, goes on from there and gets to the end. aaudio also
// tells whether it has the device for itself.
//
// Skipped off Android.

import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '_helpers/device_probes.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  if (!Platform.isAndroid) return;

  late Player player;
  late List<PlayerError> errors;

  setUp(() async {
    player = Player();
    errors = [];
    player.stream.error.listen(errors.add);
    await player.setVolume(0);
  });

  tearDown(() async {
    await player.stop();
    await player.dispose();
  });

  Future<double> timePos() async =>
      double.parse(await player.getRawProperty('time-pos') ?? 'nan');

  Future<void> playOn(String driver, String path) async {
    await player.open(Media(path), play: true);
    await player.stream.position
        .firstWhere((p) => p > const Duration(milliseconds: 500))
        .timeout(const Duration(seconds: 10));
    expect(player.state.output.currentAo, driver, reason: '$errors');
  }

  /// The seconds of sound that go by in each second of the clock. The
  /// position moves in steps of 0.1 s, so 4 s tell it within 0.05.
  Future<double> speed() async {
    final clock = Stopwatch()..start();
    final from = await timePos();
    await Future<void>.delayed(const Duration(seconds: 4));
    return (await timePos() - from) * 1e6 / clock.elapsedMicroseconds;
  }

  /// aaudio came with Android 8 (API 26).
  Future<bool> missing(String driver) async =>
      driver == 'aaudio' && await androidApi() < 26;

  for (final driver in ['audiotrack', 'aaudio', 'opensles']) {
    testWidgets('$driver plays, pauses, goes on and ends', (_) async {
      if (await missing(driver)) {
        markTestSkipped('$driver needs Android 8');
        return;
      }
      await player.setAudioDriver(driver);
      await playOn(driver, await writeToneWav('outputs_10s.wav', 10));
      expect(await speed(), closeTo(1, 0.06));

      await player.pause();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final stopped = await timePos();
      await Future<void>.delayed(const Duration(seconds: 1));
      final paused = await timePos();
      // opensles has no pause: mpv drops what the device held, 0.25 s, and the
      // position goes on to where the sound starts again.
      expect(
        paused - stopped,
        inInclusiveRange(0, driver == 'opensles' ? 0.26 : 0),
        reason: 'the position while paused',
      );

      final resumed = Stopwatch()..start();
      await player.play();
      await Future<void>.delayed(const Duration(seconds: 1));
      final after = await timePos() - paused;
      expect(
        after,
        closeTo(resumed.elapsedMicroseconds / 1e6, 0.4),
        reason: 'the position goes on from the pause',
      );

      await player.seek(const Duration(seconds: 9));
      await player.stream.completed
          .firstWhere((done) => done)
          .timeout(const Duration(seconds: 5));
      expect(player.state.output.currentAo, driver);
      expect(errors, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 60)));
  }

  testWidgets('exclusive mode on aaudio and audiotrack', (_) async {
    if (await skipBeforeRelease(player, 36)) return;
    final tone = await writeToneWav('outputs_30s.wav', 30);
    await playOn('audiotrack', tone);
    expect(player.state.output.exclusive, ExclusiveOutput.off);
    await player.setAudioExclusive(true);
    await player.stream.position
        .firstWhere((_) => player.state.output.exclusive != ExclusiveOutput.off)
        .timeout(const Duration(seconds: 10));
    expect(player.state.output.exclusive, ExclusiveOutput.unsupported);
    expect(errors, isEmpty, reason: 'a driver without the mode is no error');
    if (await missing('aaudio')) return;

    await player.setRawProperty('aaudio-performance-mode', 'low-latency');
    await player.setAudioDriver('aaudio');
    await player.stream.position
        .firstWhere(
          (_) =>
              player.state.output.currentAo == 'aaudio' &&
              player.state.output.exclusive != ExclusiveOutput.unsupported,
        )
        .timeout(const Duration(seconds: 10));
    // The device decides. Either way the music goes on, and the app knows.
    final got = player.state.output.exclusive;
    // ignore: avoid_print
    print('[outputs] aaudio, exclusive mode: ${got.name}');
    expect(got, isIn([ExclusiveOutput.active, ExclusiveOutput.refused]));
    expect(
      errors.whereType<LogError>(),
      hasLength(got == ExclusiveOutput.refused ? 1 : 0),
    );
    expect(await speed(), closeTo(1, 0.06));
  }, timeout: const Timeout(Duration(seconds: 60)));
}
