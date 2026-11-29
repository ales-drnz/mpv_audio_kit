// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// Real phone calls on the Android emulator (issue #32). The test prints
// "[host] <command>" and waits; scripts/ci/android_emulator.sh runs the
// command from the host: `gsm call`, `gsm accept` and `gsm cancel` of the
// emulator console, through which Telecom takes and gives back the audio
// focus as for a call on a phone, and `noisy`, ACTION_AUDIO_BECOMING_NOISY
// sent as root (the emulator has no headset port that AudioService could
// unplug). The emulator has no external output either: after an unplug,
// the end of a call must leave the player paused. Images without
// telephony (TV, Wear) skip the file in the script.

import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '_helpers/device_probes.dart';
import '_helpers/session_probe.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  group('Android real calls', () {
    if (!Platform.isAndroid) return;

    /// Asks the script for [command]. It runs commands in the order they
    /// are printed, as soon as it reads them.
    void host(String command) {
      // ignore: avoid_print
      print('[host] $command');
    }

    Future<void> until(
      bool Function() done,
      String what, {
      Duration timeout = const Duration(seconds: 20),
    }) async {
      final deadline = DateTime.now().add(timeout);
      while (!done()) {
        if (DateTime.now().isAfter(deadline)) {
          fail(
            '$what never happened: run this test through '
            'scripts/ci/android_emulator.sh',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    /// A player that plays a long tone with the media session on.
    Future<Player> playing(String title) async {
      final player = Player();
      addTearDown(() async {
        await player.setMediaSession(null);
        await player.dispose();
      });
      await player.setVolume(0);
      await player.setMediaSession(MediaSession(title: title));
      await player.open(
        Media(await writeToneWav('$title.wav', 120)),
        play: true,
      );
      await until(
        () =>
            player.state.playback.playing &&
            player.state.playback.position > const Duration(milliseconds: 300),
        'playback',
      );
      return player;
    }

    testWidgets('a call pauses the player, and its end resumes it', (_) async {
      final player = await playing('call');
      host('gsm call');
      host('gsm accept');
      await until(() => !player.state.playback.playWhenReady, 'the pause');
      await pumpUntil(
        (s) => s['suppressed'] == true,
        reader: readMediaSession,
        timeout: const Duration(seconds: 10),
      );
      host('gsm cancel');
      await until(
        () =>
            player.state.playback.playWhenReady &&
            player.state.playback.playing,
        'the resume',
      );
    }, timeout: const Timeout(Duration(seconds: 120)));

    testWidgets('an unplug right before a call leaves the player paused at '
        'its end, with no headset back', (_) async {
      final player = await playing('noisy');
      host('noisy');
      await until(
        () => !player.state.playback.playWhenReady,
        'the pause of the unplug',
      );
      host('gsm call');
      host('gsm accept');
      await pumpUntil(
        (s) => s['suppressed'] == true,
        reader: readMediaSession,
        timeout: const Duration(seconds: 10),
      );
      host('gsm cancel');
      await pumpUntil(
        (s) => s['suppressed'] == false,
        reader: readMediaSession,
        timeout: const Duration(seconds: 10),
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(
        player.state.playback.playWhenReady,
        isFalse,
        reason: 'no external output: the phone speaker must stay quiet',
      );
    }, timeout: const Timeout(Duration(seconds: 120)));

    testWidgets('a session handed to another player during a call resumes '
        'that player at its end', (_) async {
      final a = await playing('handover-a');
      host('gsm call');
      host('gsm accept');
      await until(() => !a.state.playback.playWhenReady, 'the pause of A');
      // The crossfade of an app: off on A, on for B a moment later.
      await a.setMediaSession(null);
      final b = Player();
      addTearDown(() async {
        await b.setMediaSession(null);
        await b.dispose();
      });
      await b.setVolume(0);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await b.setMediaSession(const MediaSession(title: 'handover-b'));
      await b.open(
        Media(await writeToneWav('handover-b.wav', 120)),
        play: false,
      );
      host('gsm cancel');
      await until(
        () => b.state.playback.playWhenReady && b.state.playback.playing,
        'the resume of B',
      );
    }, timeout: const Timeout(Duration(seconds: 120)));
  });
}
