// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The outputs of Android after audioserver dies, a player on each of them:
// audiotrack, aaudio from Android 8 on, and opensles. Up to libmpv-r17
// audiotrack recreated its AudioTrack on the spot, while audioserver was
// still down, and stayed silent when that failed. Now it asks mpv to reload
// the output.
//
// Needs a host that kills audioserver: scripts/ci/android_emulator.sh waits for
// the "[f278] playing" line this test prints, kills audioserver with adb
// root, checks that a new one came up, and then writes `f278_killed` in the
// app's cache directory (run-as). Android's own AudioTrack can restore the
// track by itself on a dead audioserver, and then playback never stops:
// the test waits for the file, not for a stop. Skipped off Android, and on
// a libmpv older than r18.

import 'dart:io' show File, Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:path_provider/path_provider.dart';

import '_helpers/device_probes.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  group('The Android outputs after audioserver dies', () {
    if (!Platform.isAndroid) return;

    testWidgets('they open again and the position runs again', (_) async {
      final tone = await writeToneWav('tone_120s.wav', 120);
      final outputs = <String, Player>{};
      final states = <String, List<AudioOutputState>>{};
      for (final driver in [
        'audiotrack',
        if (await androidApi() >= 26) 'aaudio',
        'opensles',
      ]) {
        final player = outputs[driver] = Player();
        final seen = states[driver] = [];
        final sub = player.stream.audioOutputState.listen(seen.add);
        addTearDown(() async {
          await sub.cancel();
          await player.stop();
          await player.dispose();
        });
        if (await skipBeforeRelease(player, 18)) return;
        await player.setVolume(0);
        await player.setAudioDriver(driver);
        await player.open(Media(tone), play: true);
        await player.stream.position
            .firstWhere((p) => p > const Duration(milliseconds: 500))
            .timeout(const Duration(seconds: 10));
        expect(player.state.output.currentAo, driver);
      }

      final killed = File(
        '${(await getTemporaryDirectory()).path}/f278_killed',
      );
      if (killed.existsSync()) killed.deleteSync();

      // The cue for the script, which kills audioserver once it reads it.
      // ignore: avoid_print
      print('[f278] playing');

      final deadline = DateTime.now().add(const Duration(seconds: 90));
      while (!killed.existsSync()) {
        if (DateTime.now().isAfter(deadline)) {
          fail(
            'audioserver was not killed within 90 s: run this test '
            'through scripts/ci/android_emulator.sh',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      // An output reloaded when its states left active; Android's AudioTrack
      // can also restore the track by itself.
      // ignore: avoid_print
      print('[f278] kill seen, states $states');

      // Back: each output active again, and its position past where it was.
      final back = DateTime.now().add(const Duration(seconds: 20));
      for (final MapEntry(key: driver, value: player) in outputs.entries) {
        final stopAt = player.state.playback.position;
        while (!(player.state.output.audioOutputState ==
                AudioOutputState.active &&
            player.state.playback.position >
                stopAt + const Duration(seconds: 1))) {
          if (DateTime.now().isAfter(back)) {
            fail(
              '$driver did not come back: state '
              '${player.state.output.audioOutputState}, position '
              '${player.state.playback.position} (stopped at $stopAt), '
              'states ${states[driver]}',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        // Not on the null output, whose position runs too.
        expect(player.state.output.currentAo, driver);
      }
      expect(threadExists(audiotrackThread), isTrue);
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
