// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// What only the system of Android can show: a file of a content provider,
// played and refused; a media browser that reads the library of the app and
// starts an item, as a car does; the media session of an engine whose
// activity is made again. The Kotlin side is in the test app (TestFiles,
// TestLibrary, SecondActivity). Skipped off Android.

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit_test_app/engine_exit_entry.dart';

import '_helpers/device_probes.dart';
import '_helpers/session_probe.dart';

const _files = 'content://com.alesdrnz.mpv_audio_kit_test_app.files';
const _library = MethodChannel('mpv_audio_kit_test_app/library');
const _engine = MethodChannel('mpv_audio_kit_test_app/engine');

/// As long as the slowest emulator needs: nothing is measured.
const _long = Duration(seconds: 60);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('Android system', () {
    if (!Platform.isAndroid) return;

    setUpAll(() => MpvAudioKit.ensureInitialized(hotRestartCleanup: false));

    Future<Player> silent() async {
      final player = Player();
      addTearDown(player.dispose);
      await player.setRawProperty('ao', 'null');
      return player;
    }

    testWidgets('a file of a content provider plays to its end, and a '
        'refused one throws', (_) async {
      final player = await silent();
      final ends = <MpvFileEndedEvent>[];
      final sub = player.stream.endFile.listen(ends.add);
      addTearDown(sub.cancel);
      await player.open(
        Media('$_files${await writeToneWav('provider.wav', 2)}'),
        play: true,
      );
      if (!player.state.playback.completed) {
        await player.stream.completed.firstWhere((c) => c).timeout(_long);
      }
      // The last entry parks on its end: nothing ended until it is replaced.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final playback = player.state.playback;
      expect(playback.completed, isTrue);
      expect(playback.duration.inMilliseconds, closeTo(2000, 50));
      expect(playback.position.inMilliseconds, closeTo(2000, 50));
      expect(ends, isEmpty);

      await expectLater(
        player.open(const Media('$_files/refused')),
        throwsA(isA<SourceException>()),
      );
    });

    testWidgets('a media browser reads the library and starts an item', (
      _,
    ) async {
      final player = await silent();
      final tone = await writeToneWav('library.wav', 60);
      final chosen = <Object?>[];
      _library.setMethodCallHandler((call) async {
        chosen.add(call.arguments);
        await player.open(Media(tone), play: true);
      });
      addTearDown(() async {
        await _library.invokeMethod<void>('close');
        _library.setMethodCallHandler(null);
        await player.setMediaSession(null);
      });
      await player.setMediaSession(const MediaSession(title: 'Library'));
      expect(await _library.invokeListMethod<String>('browse').timeout(_long), [
        'tone',
      ]);
      await _library.invokeMethod<void>('choose', 'tone');
      await player.stream.position
          .firstWhere((p) => p > const Duration(milliseconds: 300))
          .timeout(_long);
      expect(chosen, ['tone']);
    });

    testWidgets('the session stays when the activity is made again', (_) async {
      final inbox = ReceivePort();
      IsolateNameServer.removePortNameMapping(engineSessionPortName);
      IsolateNameServer.registerPortWithName(
        inbox.sendPort,
        engineSessionPortName,
      );
      final answers = StreamIterator<Object?>(inbox);
      addTearDown(() async {
        await _engine.invokeMethod<void>('destroy');
        IsolateNameServer.removePortNameMapping(engineSessionPortName);
        await answers.cancel();
      });
      Future<Object?> next() async {
        expect(await answers.moveNext().timeout(_long), isTrue);
        return answers.current;
      }

      await _engine.invokeMethod<void>('start', {
        'library': 'package:mpv_audio_kit_test_app/engine_exit_entry.dart',
        'function': 'engineSessionMain',
      });
      final second = (await next())! as SendPort;
      await _engine.invokeMethod<void>('show').timeout(_long);
      // Each enable is on its way while the activity goes and comes.
      for (var i = 0; i < 5; i++) {
        final again = _engine.invokeMethod<void>('recreate').timeout(_long);
        second.send('enable');
        expect(await next(), 'accepted', reason: 'round $i');
        await again;
      }
      await pumpUntil(
        (s) => s['title'] == 'Second engine',
        reader: readMediaSession,
        timeout: _long,
      );
      await _engine.invokeMethod<void>('hide').timeout(_long);
    });
  });
}
