// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The app scripts/ci/windows_close.ps1 opens and closes by its window, as a
// user does: `flutter test` ends the app without that, so no integration
// test sees the engine go. The arguments are the file to write once ready,
// and a track: with one, the app is closed while it plays with the OS media
// session on, or, with a URL whose server is away, while the entry waits
// for the network and its attempts go on. Nothing is disposed: the engine
// goes away under the player.

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.expand());
  await WidgetsBinding.instance.endOfFrame;
  final ready = File(args.first);
  try {
    if (args.length > 1) await _play(args[1]);
    ready.writeAsStringSync('ready');
  } catch (e) {
    ready.writeAsStringSync('failed: $e');
  }
}

Future<void> _play(String path) async {
  MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  final player = Player();
  await player.setRawProperty('ao', 'null');
  await player.setLoop(Loop.file);
  await player.setMediaSession(const MediaSession(title: 'Closing'));
  await player.open(Media(path), play: true);
  if (path.startsWith('http')) {
    await player.stream.networkWait
        .firstWhere((w) => w.phase == NetworkWaitPhase.waiting && w.attempt > 0)
        .timeout(const Duration(seconds: 20));
    return;
  }
  await player.stream.position
      .firstWhere((p) => p > const Duration(milliseconds: 300))
      .timeout(const Duration(seconds: 20));
}
