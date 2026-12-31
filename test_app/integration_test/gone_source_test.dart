// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// A track whose source stops in the middle, on the device: the cases of
// _helpers/gone_cases.dart, with their server in the app.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '_helpers/device_probes.dart';
import '_helpers/gone_cases.dart';
import '_helpers/gone_server.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MpvAudioKit.ensureInitialized();

  late GoneServer server;

  setUpAll(() async {
    final data = await rootBundle.load('assets/fixtures/fragments_8s.mp4');
    server = await GoneServer.start(Uint8List.sublistView(data));
  });
  tearDownAll(() => server.close());

  for (final gone in goneCases) {
    testWidgets(gone.name, (tester) async {
      await tester.runAsync(() async {
        final player = Player();
        try {
          await player.ready;
          if (await skipBeforeRelease(player, gone.release)) return;
          await gone.run(player, server.url);
        } finally {
          await player.dispose();
        }
      });
    }, timeout: const Timeout(Duration(minutes: 4)));
  }
}
