// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.

// The cases of every platform (test/_helpers/cases/cases.dart) in the app.
// Their lines go to the log, where scripts/ci/case_report.py reads them. They
// are under test/ because flutter test serves a browser nothing else.

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../test/_helpers/cases/cases.dart';
import '../../test/_helpers/cases/host_io.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MpvAudioKit.ensureInitialized();

  late IoCaseHost host;

  setUpAll(() async {
    host = await IoCaseHost.start(const String.fromEnvironment('MAK_PLATFORM'));
    // ignore: avoid_print
    print(announcement);
  });
  tearDownAll(() => host.close());

  for (final c in cases) {
    testWidgets('${c.id} ${c.name}', (tester) async {
      final r = (await tester.runAsync(() => runCase(c, host)))!;
      // ignore: avoid_print
      print(caseLine(c, r));
      if (r.result == 'skip') markTestSkipped(r.why);
      if (r.result == 'fail') fail(r.why);
    }, timeout: const Timeout(Duration(minutes: 9)));
  }
}
