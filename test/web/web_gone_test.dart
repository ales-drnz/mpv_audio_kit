// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// A track whose source stops in the middle, in the browser: the cases that
// the phones run (test_app/integration_test/_helpers/gone_cases.dart), on the
// server that with_net_server.sh starts, without which the file skips.

@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:mpv_audio_kit/src/internals/library/libmpv_release.dart';

import '../../test_app/integration_test/_helpers/gone_cases.dart';
import '../_helpers/release_gate.dart';
import 'web_module_helper.dart';

const String _server = String.fromEnvironment('MAK_WEB_GONE');

void main() {
  // A module of another release fails the player: the pin tells which it is.
  final release = releaseNumber(libmpvRelease)!;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestModule();
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  group('gone', skip: _server.isEmpty ? 'needs with_net_server.sh' : null, () {
    for (final gone in goneCases) {
      test(
        gone.name,
        skip: release < gone.release
            ? 'tests a fix of libmpv-r${gone.release}, the pin is r$release'
            : null,
        () async {
          final player = Player();
          addTearDown(player.dispose);
          await player.ready;
          await gone.run(player, _server);
        },
        timeout: const Timeout(Duration(minutes: 4)),
      );
    }
  });
}
