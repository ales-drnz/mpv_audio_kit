// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

@TestOn('mac-os || linux || windows')
library;

import 'package:test/test.dart';

import '../../_helpers/setter_test_helpers.dart';

void main() {
  final fx = defaultFixturePath();
  runtimeSuite(fixturePath: fx, () {
    test('seek(exact) / seekToPercent / revertSeek move the playhead', () async {
      final player = await buildPlayerWithFixture(fixturePath: fx);
      addTearDown(player.dispose);

      bool near(int ms, [int tol = 120]) =>
          (player.state.playback.position.inMilliseconds - ms).abs() <= tol;
      // Poll the state snapshot (robust under load) until the seek lands.
      Future<void> waitNear(int ms) => waitUntil(
        () => near(ms),
        reason: () =>
            'expected ~${ms}ms, was ${player.state.playback.position}',
      );

      await player.seek(const Duration(milliseconds: 600), exact: true);
      await waitNear(600); // exact absolute seek

      // revert-seek undoes the seek session, returning to the pre-seek position.
      await player.revertSeek();
      await waitNear(0);

      await player.seekToPercent(25, exact: true);
      await waitNear(250); // 25% of the ~1s fixture
    }, timeout: const Timeout(Duration(seconds: 25)));

    test('an absolute seek before the start goes to the start', () async {
      final player = await buildPlayerWithFixture(fixturePath: fx);
      addTearDown(player.dispose);
      await player.seek(const Duration(milliseconds: 700), exact: true);
      await waitUntil(
        () => player.state.playback.position.inMilliseconds > 600,
      );
      // An app's "back 15 s" near the start: mpv alone counts a negative
      // absolute time from the end of the file.
      final restarted = player.stream.seekCompleted.first.timeout(
        const Duration(seconds: 5),
      );
      await player.seek(const Duration(milliseconds: -200), exact: true);
      await restarted;
      await waitUntil(
        () => player.state.playback.position.inMilliseconds < 100,
        reason: () =>
            'expected the start, was ${player.state.playback.position}',
      );
    }, timeout: const Timeout(Duration(seconds: 25)));
  });
}
