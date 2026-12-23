// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// On iOS: MediaSession.mixWithOthers puts the mixWithOthers option on the
// shared audio session, and mpv's audio output, which sets the category
// at every opening, keeps it. Up to libmpv-r27 the output set the category
// with no options and the option was gone as soon as a file played. Read
// back through the plugin's debug probe, which reports whether the session
// mixes. Skipped off iOS, and on a libmpv older than r28.

import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '_helpers/asset_fixture.dart';
import '_helpers/device_probes.dart';

const _probe = MethodChannel('mpv_audio_kit/media_session');

Future<bool?> _sessionMixes() async {
  final raw = await _probe.invokeMethod<Map<Object?, Object?>>(
    'debugNowPlayingInfo',
  );
  return raw?['sessionMixesWithOthers'] as bool?;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  group('iOS mixWithOthers', () {
    if (!Platform.isIOS) return;

    testWidgets('the session mixes through the opening of the output, '
        'and stops mixing when turned off', (_) async {
      final player = Player();
      addTearDown(() async {
        await player.setMediaSession(null);
        await player.stop();
        await player.dispose();
      });
      if (await skipBeforeRelease(player, 28)) return;
      await player.setVolume(0);
      await player.setLoop(Loop.file);
      // The option first, then the file: the output opens after it.
      await player.setMediaSession(
        const MediaSession(title: 'mix', mixWithOthers: true),
      );
      expect(await _sessionMixes(), isTrue, reason: 'set by the plugin');

      // The default output: audiounit, which sets the category.
      await player.open(
        Media(await materializeFixture('sine_440hz_1s.wav')),
        play: true,
      );
      try {
        await player.stream.currentAo
            .firstWhere((ao) => ao == 'audiounit')
            // The first open of the output in a cold app: a sound one took
            // 10.4 s on a simulator, so 30 s as in the dispose test.
            .timeout(const Duration(seconds: 30));
      } on Exception {
        fail(
          'audiounit never took the stream (current output '
          '${player.state.output.currentAo})',
        );
      }
      expect(
        await _sessionMixes(),
        isTrue,
        reason: "mpv's output cleared the option when it opened",
      );

      await player.setMediaSession(const MediaSession(title: 'mix'));
      expect(await _sessionMixes(), isFalse);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
