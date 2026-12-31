// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be
// found in the LICENSE file.
//
// The cases of every platform (test_app/integration_test/_helpers/cases) in
// Chrome with dart2wasm, on the server that with_net_server.sh starts. The
// file of the release gate comes from the app that dart2js builds
// (scripts/ci/cases_browser.sh), which runs them in every browser. They play
// through the page, so they run where the sound is allowed.

@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';

import '../../test_app/integration_test/_helpers/cases/cases.dart';
import '../../test_app/integration_test/_helpers/cases/host_web.dart';
import 'web_module_helper.dart';

const String _server = String.fromEnvironment('MAK_WEB_CASES');
const bool _autoplay = bool.fromEnvironment('MAK_WEB_AUTOPLAY');

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestModule();
    MpvAudioKit.ensureInitialized(hotRestartCleanup: false);
  });

  final skip = _server.isEmpty
      ? 'needs with_net_server.sh'
      : _autoplay
      ? null
      : 'needs the sound of the page';
  group('cases', skip: skip, () {
    for (final c in cases) {
      test('${c.id} ${c.name}', () async {
        final host = WebCaseHost(
          server: _server,
          fixtures: testUrl('fixtures'),
          moved: const {'tagged.m4a': 'extra/tagged.m4a'},
        );
        final r = await runCase(c, host);
        if (r.result == 'skip') markTestSkipped(r.why);
        if (r.result == 'fail') fail(r.why);
      }, timeout: const Timeout(Duration(minutes: 9)));
    }
  });
}
