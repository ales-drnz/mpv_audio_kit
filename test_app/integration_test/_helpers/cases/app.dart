// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The app of the Tizen, webOS and OHOS workflows, which have no flutter
// test: scripts/ci/cases_app.sh puts it in the app their flutter makes. It
// says the cases in the log, and plays one file through the output of the
// system, whose sound the workflows of webOS and OHOS record:
//
//   MAK_APP_LIB os=<system> <the libmpv it runs on>
//   MAK_APP_RESULT PASS or FAIL, with the output
//   MAK_APP_SESSION the commands of the system (OHOS)

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'cases.dart';
import 'host_io.dart';

/// Runs the app as [platform] of test/case_platforms.tsv.
Future<void> casesApp(String platform) async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ColoredBox(color: Color(0xFF000000)));
  try {
    MpvAudioKit.ensureInitialized();
    _say(
      'MAK_APP_LIB os=${Platform.operatingSystem} '
      '${MpvAudioKit.libraryPath}',
    );
    final host = await IoCaseHost.start(platform);
    // The workflow of OHOS reads the media session of an app that has just
    // started. The file webOS records into starts again at every open, so
    // what it checks comes last.
    final session = platform.startsWith('ohos');
    if (session) await _play(platform, session: true);
    await runCases(host, _say);
    if (!session) await _play(platform);
  } catch (e, s) {
    _say('MAK_APP_RESULT FAIL $e\n$s');
  }
}

// ignore: avoid_print
void _say(String line) => print(line);

/// Plays play.flac, 5 s of 440 Hz. With [session] again and again, and then
/// the media session for 5 s, noting the commands the system sends.
Future<void> _play(String platform, {bool session = false}) async {
  const outputs = {'tizen': 'tizen', 'webos': 'alsa', 'ohos': 'ohaudio'};
  final player = Player();
  await player.initialized;
  if (session) await player.setLoop(Loop.file);
  await player.open(
    const Media('asset://assets/fixtures/play.flac'),
    play: true,
  );
  final at = await player.stream.position
      .firstWhere((p) => p > const Duration(seconds: 2))
      .timeout(const Duration(seconds: 90));
  final driver = player.state.output.currentAo;
  // Not `playing` too on webOS: a slow runner can reach the end of the 5 s
  // file before this line.
  final ok =
      driver == outputs[platform.split('-').first] &&
      (player.state.playback.playing || platform.startsWith('webos'));
  _say(
    'MAK_APP_RESULT ${ok ? 'PASS' : 'FAIL'} ao=$driver position=$at '
    'params=${player.state.output.audioOutParams}',
  );
  if (session) {
    final commands = <String>[];
    final sub = player.stream.mediaSessionCommands.listen(
      (c) => commands.add(c.runtimeType.toString()),
    );
    await player.setMediaSession(
      const MediaSession(title: 'mpv_audio_kit on OHOS', artist: 'makohos'),
    );
    await Future<void>.delayed(const Duration(seconds: 5));
    _say(
      'MAK_APP_SESSION commands=$commands '
      'playing=${player.state.playback.playing}',
    );
    await sub.cancel();
    await player.setMediaSession(null);
  }
  await player.dispose();
}
