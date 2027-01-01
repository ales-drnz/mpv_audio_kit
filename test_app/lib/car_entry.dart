// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The Dart side of CarApp, the test app with lists for a car: there is no
// activity, a car asks and the engine starts for it (run_car of
// scripts/ci/android_emulator.sh). The session has as its title what was
// asked, for the car to read.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

const _car = MethodChannel('mpv_audio_kit_test_app/car');

/// The rows of each list. One with a slash at its end opens another.
const _lists = {
  'root': ['albums/'],
  'albums/': ['tone', 'gone'],
};

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MpvAudioKit.ensureInitialized();
  final player = Player();
  await player.setLoop(Loop.file);
  _car.setMethodCallHandler((call) async {
    final asked = call.arguments as String;
    if (call.method == 'children') return _lists[asked];
    if (asked == 'gone') return 'Not in your country';
    await player.setMediaSession(MediaSession(title: asked));
    await player.open(
      const Media('asset://assets/fixtures/sine_with_cover.flac'),
      play: true,
    );
    return null;
  });
  await _car.invokeMethod<void>('ready');
}
