// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The first of gone_cases.dart in an app with no test framework: the Tizen,
// webOS and OHOS workflows copy this file and the two it imports into the
// app they write, and read its line in the log.

import 'package:flutter/services.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import 'gone_cases.dart';
import 'gone_server.dart';

/// Runs the case with the asset fragments_8s.mp4: `PASS`, `FAIL` with what
/// went wrong, or `SKIP` with the release of a libmpv that lacks the fix.
Future<String> goneResult() async {
  final gone = goneCases.first;
  final player = Player();
  GoneServer? server;
  try {
    await player.ready;
    final version = await player.getRawProperty('mpv-version') ?? '';
    final release = RegExp(r'\+r(\d+)').firstMatch(version)?.group(1);
    if (release != null && int.parse(release) < gone.release) {
      return 'SKIP r$release';
    }
    final data = await rootBundle.load('assets/fragments_8s.mp4');
    server = await GoneServer.start(Uint8List.sublistView(data));
    await gone.run(player, server.url);
    return 'PASS';
  } catch (e) {
    return 'FAIL $e';
  } finally {
    await player.dispose();
    await server?.close();
  }
}
