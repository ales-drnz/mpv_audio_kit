// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The app scripts/ci/carplay.sh plays in the iOS simulator while it reads the
// screen of the car and presses its buttons. It shows nothing and has no
// CarPlay entitlement: the Now Playing screen is the system's. CAR_DIR is a
// folder of the Mac, which the simulator can read: the two tracks are there,
// and the app writes what the car asked for in commands.txt and the log of
// mpv in mpv.txt.

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

const _dir = String.fromEnvironment('CAR_DIR');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.expand());
  MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  final commands = File('$_dir/commands.txt');
  final log = File('$_dir/mpv.txt');
  final player = Player(
    configuration: const PlayerConfiguration(logLevel: LogLevel.v),
  );
  player.stream.log.listen(
    (e) => log.writeAsStringSync('$e\n', mode: FileMode.append),
  );
  player.stream.mediaSessionCommands.listen(
    (c) =>
        commands.writeAsStringSync('$c\n', mode: FileMode.append, flush: true),
  );
  await player.setMediaSession(const MediaSession());
  await player.openAll(const [
    Media('$_dir/car_1.flac'),
    Media('$_dir/car_2.flac'),
  ], play: true);
}
