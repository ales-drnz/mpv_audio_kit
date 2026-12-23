// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// On iOS: up to libmpv-r17 mpv's audio output set the shared audio
// session to the MoviePlayback mode at every init, a mode Apple means for
// video, in every app and with no media session enabled. From r18 it sets
// the `.playback` category only, and the mode stays default. Read back
// through the plugin's debug probe, which reports the session's category
// and mode on iOS. Skipped off iOS, and on a libmpv older than r18.

import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '_helpers/asset_fixture.dart';
import '_helpers/device_probes.dart';

const _probe = MethodChannel('mpv_audio_kit/media_session');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  group('iOS audio session', () {
    if (!Platform.isIOS) return;

    testWidgets('the audio output leaves the session mode at default', (
      _,
    ) async {
      final player = Player();
      addTearDown(() async {
        await player.stop();
        await player.dispose();
      });
      if (await skipBeforeRelease(player, 18)) return;
      // What the output did and when, for a failure: on a slow simulator it
      // took more than 10 s once.
      final clock = Stopwatch()..start();
      final said = <String>[];
      void note(String line) =>
          said.add('${clock.elapsedMilliseconds} ms $line');
      player.setLogLevel(LogLevel.v);
      final subs = [
        player.stream.log.listen((l) {
          if (l.prefix.startsWith('ao') || l.prefix == 'cplayer') {
            note('[${l.prefix}] ${l.text.trim()}');
          }
        }),
        player.stream.currentAo.listen((ao) => note("current output '$ao'")),
      ];
      addTearDown(() => Future.wait(subs.map((s) => s.cancel())));
      final fixture = await materializeFixture('sine_440hz_1s.wav');
      await player.setVolume(0);
      await player.setLoop(Loop.file);
      // The default output: audiounit, which configures the session.
      note('open');
      await player.open(Media(fixture), play: true);
      note('opened');
      try {
        await player.stream.currentAo
            .firstWhere((ao) => ao == 'audiounit')
            // The first open of the output in a cold app: a sound one took
            // 10.4 s on a simulator, so 30 s as in the dispose test.
            .timeout(const Duration(seconds: 30));
      } on Exception {
        fail(
          'audiounit never took the stream (current output '
          '${player.state.output.currentAo}): the session was not configured\n'
          '${said.join('\n')}',
        );
      }
      // ignore: avoid_print
      print(
        'ios session: the output opened in ${clock.elapsedMilliseconds} ms',
      );
      // 2 to 14 s on the simulators of six checks: where a slow one waited.
      if (clock.elapsed > const Duration(seconds: 5)) {
        // ignore: avoid_print
        print(said.join('\n'));
      }
      final raw = await _probe.invokeMethod<Map<Object?, Object?>>(
        'debugNowPlayingInfo',
      );
      final snapshot = Map<String, Object?>.from(raw ?? const {});
      expect(snapshot['sessionCategory'], 'AVAudioSessionCategoryPlayback');
      expect(
        snapshot['sessionMode'],
        'AVAudioSessionModeDefault',
        reason: 'mpv set the session mode: $snapshot',
      );
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
