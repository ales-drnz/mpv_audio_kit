// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// SMTC on the real Windows API. The probe reads back what the
// SystemMediaTransportControls of the process hold (the smtc* keys of
// debugMediaSessionState in windows/media_session_smtc.cpp), so a green run
// proves that the session reached the transport controls, not only the
// plugin's copy of it, and a button pressed through the system reaches the
// player. CI runs it in the Build Windows job of ci.yml.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '_helpers/asset_fixture.dart';
import '_helpers/cover_file.dart';
import '_helpers/session_probe.dart';

/// Presses Pause in the media flyout of Windows, for the session of the test:
/// GlobalSystemMediaTransportControlsSessionManager is what the flyout and
/// the media keys use. Exits with 1 when the system has no such session.
const _pressPause = r'''
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$asTask = [WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
  $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
  $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } |
  Select-Object -First 1
function Wait($operation, $type) {
  $task = $asTask.MakeGenericMethod($type).Invoke($null, @($operation))
  $task.Wait() | Out-Null
  $task.Result
}
$control = 'Windows.Media.Control.GlobalSystemMediaTransportControlsSession'
$manager = [Type]"${control}Manager, Windows.Media.Control, ContentType=WindowsRuntime"
$properties = [Type]"${control}MediaProperties, Windows.Media.Control, ContentType=WindowsRuntime"
$sessions = (Wait ($manager::RequestAsync()) $manager).GetSessions()
foreach ($session in $sessions) {
  if ((Wait ($session.TryGetMediaPropertiesAsync()) $properties).Title -ne 'Button') { continue }
  if (Wait ($session.TryPauseAsync()) ([bool])) { exit 0 }
  Write-Output 'the session refused the button'; exit 1
}
Write-Output "no session of the test among $($sessions.Count)"; exit 1
''';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  group('SMTC read back from the transport controls', () {
    late Player player;

    setUp(() async {
      player = Player(
        configuration: const PlayerConfiguration(logLevel: LogLevel.off),
      );
      await player.setRawProperty('ao', 'null');
    });

    tearDown(() async {
      await player.setMediaSession(null);
      await player.stop();
      await player.dispose();
    });

    testWidgets('tags, cover and play state reach the transport controls', (
      _,
    ) async {
      final tagged = await materializeFixture('tagged.m4a');
      await player.setMediaSession(const MediaSession());
      await player.open(Media(tagged), play: false);

      final np = await pumpUntil(
        (s) => s['smtcCreated'] == false || s['smtcTitle'] == 'Tagged Title',
        reader: readMediaSession,
      );
      expect(
        np['smtcCreated'],
        isTrue,
        reason: 'the plugin could not create the SMTC on this host: $np',
      );
      expect(np['smtcEnabled'], isTrue);
      expect(np['smtcArtist'], 'Tagged Artist');
      expect(np['smtcAlbum'], 'Tagged Album');
      expect(np['smtcThumbnail'], isTrue, reason: 'the embedded cover: $np');
      // Changing while the file loads, then the intent of open(play: false).
      await pumpUntil(
        (s) => s['smtcStatus'] == 'paused',
        reader: readMediaSession,
      );

      await player.play();
      await pumpUntil(
        (s) => s['smtcStatus'] == 'playing',
        reader: readMediaSession,
      );

      await player.pause();
      await pumpUntil(
        (s) => s['smtcStatus'] == 'paused',
        reader: readMediaSession,
      );
    }, skip: !Platform.isWindows);

    testWidgets('a file:// cover whose path is not ASCII is the thumbnail', (
      _,
    ) async {
      // The plugin decoded the URL with PathCreateFromUrlW into a
      // MAX_PATH buffer. The package reads the file now and sends bytes.
      final fixture = await materializeFixture('with_chapters.mka');
      await player.setMediaSession(const MediaSession(title: 'Cover'));
      await player.open(
        Media(fixture, extras: {'art': await coverFileUrl()}),
        play: false,
      );
      await pumpUntil(
        (s) => s['smtcThumbnail'] == true,
        reader: readMediaSession,
      );
    }, skip: !Platform.isWindows);

    testWidgets('a button of the system reaches the player', (_) async {
      final fixture = await materializeFixture('sine_440hz_1s.wav');
      await player.setLoop(Loop.file);
      await player.setMediaSession(const MediaSession(title: 'Button'));
      await player.open(Media(fixture), play: true);
      await pumpUntil(
        (s) => s['smtcTitle'] == 'Button' && s['smtcStatus'] == 'playing',
        reader: readMediaSession,
      );
      final paused = player.stream.playing.firstWhere((p) => !p);
      // The first start of PowerShell on a new machine takes a while.
      final button = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        _pressPause,
      ]).timeout(const Duration(minutes: 2));
      expect(
        button.exitCode,
        0,
        reason: 'the system did not press: ${button.stdout}${button.stderr}',
      );
      await paused.timeout(const Duration(seconds: 30));
    }, skip: !Platform.isWindows);

    testWidgets('disable stops and clears the transport controls', (_) async {
      final fixture = await materializeFixture('with_chapters.mka');
      await player.open(Media(fixture), play: false);
      await player.setMediaSession(const MediaSession(title: 'E2E'));
      await pumpUntil((s) => s['smtcTitle'] == 'E2E', reader: readMediaSession);

      await player.setMediaSession(null);
      final np = await pumpUntil(
        (s) => s['smtcStatus'] == 'stopped',
        reader: readMediaSession,
      );
      expect(np['smtcEnabled'], isFalse);
      expect(np['smtcTitle'], '');
      expect(np['smtcThumbnail'], isFalse);
    }, skip: !Platform.isWindows);
  });
}
